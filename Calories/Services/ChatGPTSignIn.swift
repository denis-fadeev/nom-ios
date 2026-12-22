import CryptoKit
import Foundation
import Network
import Security

struct ChatGPTSignIn {
    static let planScope = "chatgpt.tokens.use.direct"
    static let invokeScope = "resource.invoke"
    static let scopes = "openid profile email offline_access \(invokeScope) \(planScope)"

    let state = randomValue()
    let nonce = randomValue()
    let verifier = randomValue()

    var challenge: String { Data(SHA256.hash(data: Data(verifier.utf8))).base64URL }

    func url(port: UInt16, hostID: String, existing: ChatGPTCredential?) -> URL {
        var url = URLComponents(string: "\(ChatGPTAPI.issuer)/api/accounts/authorize")!
        var parameters = [
            "client_id": existing?.clientID ?? "dynamic_agent_client",
            "ext_agent_host_id": hostID,
            "response_type": "code",
            "redirect_uri": Self.redirectURI(port),
            "scope": Self.scopes,
            "resource": ChatGPTAPI.resource,
            "state": state,
            "nonce": nonce,
            "code_challenge_method": "S256",
            "code_challenge": challenge
        ]
        if let existing {
            if let hint = existing.idToken { parameters["id_token_hint"] = hint }
            if let email = existing.email { parameters["login_hint"] = email }
            if !existing.hasPlan { parameters["prompt"] = "consent" }
        } else {
            parameters["agent_name_hint"] = "Nom!"
        }
        // Encode plus signs too, including plus-addresses in login_hint.
        url.percentEncodedQuery = Self.form(parameters)
        return url.url!
    }

    func complete(callback: URLComponents, port: UInt16, existing: ChatGPTCredential?) async throws -> ChatGPTCredential {
        guard callback.queryItems?.first(where: { $0.name == "state" })?.value == state else {
            throw ChatGPTError.invalidIdentity
        }
        let values = callback.queryItems ?? []
        if let error = values.first(where: { $0.name == "error" })?.value {
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
            let code = !error.isEmpty && error.utf8.count <= 64
                && error.unicodeScalars.allSatisfy(allowed.contains) ? error : nil
            throw ChatGPTError.signInDeclined(code)
        }
        guard let code = values.first(where: { $0.name == "code" })?.value,
              !code.isEmpty else { throw ChatGPTError.callbackUnavailable }
        let callbackID = values.first(where: { $0.name == "client_id" })?.value
        guard let clientID = existing?.clientID ?? callbackID,
              clientID != "dynamic_agent_client", !clientID.isEmpty,
              callbackID == nil || callbackID == clientID else { throw ChatGPTError.invalidIdentity }

        let reply = try await Self.exchange([
            "grant_type": "authorization_code", "client_id": clientID, "code": code,
            "redirect_uri": Self.redirectURI(port), "code_verifier": verifier
        ])
        guard let idToken = reply.idToken else { throw ChatGPTError.invalidIdentity }
        let identity = try await ChatGPTIdentity.verify(
            token: idToken, clientID: clientID, nonce: nonce, accessToken: reply.accessToken
        )
        if let existing, identity.subject != existing.subject { throw ChatGPTError.invalidIdentity }

        let scopes = Set(reply.scope?.split(separator: " ").map(String.init) ?? [])
        let credential = ChatGPTCredential(
            clientID: clientID, subject: identity.subject, email: identity.email, idToken: idToken,
            accessToken: reply.accessToken, refreshToken: reply.refreshToken, scopes: scopes,
            expiresAt: Date.now.addingTimeInterval(reply.expiresIn ?? 0)
        )
        if credential.hasPlan {
            guard reply.tokenType?.lowercased() == "bearer", credential.accessToken?.isEmpty == false,
                  let expiresIn = reply.expiresIn, expiresIn > 0 else { throw ChatGPTError.invalidIdentity }
        }
        return credential
    }

    static func refresh(_ credential: ChatGPTCredential) async throws -> ChatGPTCredential {
        guard let refreshToken = credential.refreshToken else { throw ChatGPTError.signInRequired }
        let reply = try await exchange([
            "grant_type": "refresh_token", "client_id": credential.clientID, "refresh_token": refreshToken
        ])
        guard reply.tokenType?.lowercased() == "bearer", let token = reply.accessToken, !token.isEmpty,
              let expiresIn = reply.expiresIn, expiresIn > 0,
              let replacement = reply.refreshToken, !replacement.isEmpty else {
            throw ChatGPTError.invalidIdentity
        }
        var refreshed = credential
        refreshed.accessToken = token
        refreshed.expiresAt = Date.now.addingTimeInterval(expiresIn)
        refreshed.refreshToken = replacement
        if let scope = reply.scope { refreshed.scopes = Set(scope.split(separator: " ").map(String.init)) }
        return refreshed
    }

    private struct Tokens: Decodable {
        let accessToken: String?
        let refreshToken: String?
        let idToken: String?
        let tokenType: String?
        let expiresIn: TimeInterval?
        let scope: String?

        private enum CodingKeys: String, CodingKey {
            case accessToken = "access_token", refreshToken = "refresh_token", idToken = "id_token"
            case tokenType = "token_type", expiresIn = "expires_in", scope
        }
    }

    private struct TokenError: Decodable {
        let error: String?
    }

    private static func exchange(_ parameters: [String: String]) async throws -> Tokens {
        var request = URLRequest(url: URL(string: "\(ChatGPTAPI.issuer)/api/accounts/oauth/token")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(form(parameters.merging(["resource": ChatGPTAPI.resource]) { value, _ in value }).utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ChatGPTError.incomplete }
        guard response.statusCode == 200 else {
            let code = (try? JSONDecoder().decode(TokenError.self, from: data))?.error
            let expiredGrants: Set<String> = [
                "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                "refresh_token_invalidated", "refresh_token_reused"
            ]
            if parameters["grant_type"] == "refresh_token", let code, expiredGrants.contains(code) {
                throw ChatGPTError.signInRequired
            }
            throw ChatGPTError.service(status: response.statusCode, code: code,
                                       requestID: response.value(forHTTPHeaderField: "x-request-id")
                                           ?? response.value(forHTTPHeaderField: "openai-request-id"))
        }
        return try JSONDecoder().decode(Tokens.self, from: data)
    }

    private static func randomValue() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes).base64URL
    }

    private static func redirectURI(_ port: UInt16) -> String {
        "http://127.0.0.1:\(port)/auth/callback"
    }

    private static func form(_ values: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return values.sorted(by: { $0.key < $1.key }).map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
    }
}

/// OpenAI requires an HTTP redirect to 127.0.0.1. iOS presents the system browser
/// over the app while this listener receives the OAuth callback.
@MainActor
final class ChatGPTCallback {
    private let listener: NWListener
    private let state: String
    private var registered: CheckedContinuation<UInt16, any Error>?
    private var callback: CheckedContinuation<URLComponents, any Error>?
    private var result: Result<URLComponents, any Error>?
    private var accepted = false
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(state: String) throws {
        self.state = state
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.acceptLocalOnly = true
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            registered = continuation
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in self?.handleListenerState(state) }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    guard let self, self.result == nil, self.connections.count < 8 else {
                        connection.cancel()
                        return
                    }
                    self.connections[ObjectIdentifier(connection)] = connection
                    connection.start(queue: .main)
                    self.read(connection)
                }
            }
            listener.start(queue: .main)
        }
    }

    func waitForCallback() async throws -> URLComponents {
        if let result { return try result.get() }
        return try await withCheckedThrowingContinuation { callback = $0 }
    }

    func cancel() { finish(.failure(ChatGPTError.signInCancelled)) }

    func browserEnded(_ error: ChatGPTError) {
        // If the browser closes once the trusted request has arrived, finish sending its response
        // and use the existing callback instead of discarding the authorization code.
        guard !accepted else { return }
        finish(.failure(error))
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            guard let port = listener.port?.rawValue else {
                finish(.failure(ChatGPTError.callbackUnavailable))
                return
            }
            registered?.resume(returning: port)
            registered = nil
        case .failed, .cancelled, .waiting:
            finish(.failure(ChatGPTError.callbackUnavailable))
        default:
            break
        }
    }

    private func read(_ connection: NWConnection, buffer: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { [weak self] data, _, eof, error in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                if error != nil {
                    self.close(connection)
                    return
                }
                var request = buffer
                if let data { request.append(data) }
                if request.count > 16_384 {
                    self.close(connection)
                } else if let end = request.range(of: Data("\r\n\r\n".utf8)) {
                    self.handleRequest(Data(request[..<end.lowerBound]), connection: connection)
                } else if eof {
                    self.close(connection)
                } else {
                    self.read(connection, buffer: request)
                }
            }
        }
    }

    private func handleRequest(_ data: Data, connection: NWConnection) {
        let headers = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
        let request = headers.first?.split(separator: " ") ?? []
        guard request.count == 3, request[0] == "GET", request[1].hasPrefix("/auth/callback?"),
              let callback = URLComponents(string: String(request[1])),
              callback.path == "/auth/callback",
              callback.queryItems?.filter({ $0.name == "state" }).count == 1,
              callback.queryItems?.first(where: { $0.name == "state" })?.value == state,
              let port = listener.port?.rawValue,
              headers.contains(where: { $0.lowercased() == "host: 127.0.0.1:\(port)" }),
              !accepted else {
            respond("400 Bad Request", text: "This is not a valid Nom! sign-in request.", connection: connection)
            return
        }
        accepted = true
        respond("200 OK", text: "Returning to Nom!…", connection: connection, callback: callback)
    }

    private func respond(_ status: String, text: String, connection: NWConnection, callback: URLComponents? = nil) {
        let response = """
        HTTP/1.1 \(status)\r
        Content-Type: text/plain; charset=utf-8\r
        Content-Length: \(text.utf8.count)\r
        Cache-Control: no-store\r
        Referrer-Policy: no-referrer\r
        Connection: close\r
        \r
        \(text)
        """
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                self.close(connection)
                if let callback { self.finish(.success(callback)) }
            }
        })
    }

    private func close(_ connection: NWConnection) {
        connection.cancel()
        connections.removeValue(forKey: ObjectIdentifier(connection))
    }

    private func finish(_ result: Result<URLComponents, any Error>) {
        guard self.result == nil else { return }
        self.result = result
        registered?.resume(throwing: ChatGPTError.callbackUnavailable)
        registered = nil
        callback?.resume(with: result)
        callback = nil
        listener.cancel()
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
    }
}

private struct ChatGPTIdentity: Decodable {
    let subject: String
    let email: String?
    let issuer: String
    let audience: [String]
    let authorizedParty: String?
    let expires: TimeInterval
    let issuedAt: TimeInterval
    let nonce: String
    let accessTokenHash: String?

    private enum CodingKeys: String, CodingKey {
        case subject = "sub", issuer = "iss", audience = "aud", authorizedParty = "azp"
        case expires = "exp", issuedAt = "iat", email, nonce, accessTokenHash = "at_hash"
    }

    init(from decoder: any Decoder) throws {
        let claims = try decoder.container(keyedBy: CodingKeys.self)
        subject = try claims.decode(String.self, forKey: .subject)
        email = try claims.decodeIfPresent(String.self, forKey: .email)
        issuer = try claims.decode(String.self, forKey: .issuer)
        if let audiences = try? claims.decode([String].self, forKey: .audience) {
            audience = audiences
        } else {
            audience = [try claims.decode(String.self, forKey: .audience)]
        }
        authorizedParty = try claims.decodeIfPresent(String.self, forKey: .authorizedParty)
        expires = try claims.decode(TimeInterval.self, forKey: .expires)
        issuedAt = try claims.decode(TimeInterval.self, forKey: .issuedAt)
        nonce = try claims.decode(String.self, forKey: .nonce)
        accessTokenHash = try claims.decodeIfPresent(String.self, forKey: .accessTokenHash)
    }

    private struct Header: Decodable { let alg: String; let kid: String }
    private struct JWKS: Decodable { let keys: [JWK] }
    private struct JWK: Decodable {
        let kid: String
        let kty: String
        let use: String?
        let alg: String?
        let n: String?
        let e: String?
    }

    static func verify(token: String, clientID: String, nonce: String, accessToken: String?) async throws -> ChatGPTIdentity {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let decoder = JSONDecoder()
        guard parts.count == 3, let headerData = Data(base64URL: parts[0]),
              let payloadData = Data(base64URL: parts[1]), let signature = Data(base64URL: parts[2]),
              let header = try? decoder.decode(Header.self, from: headerData), header.alg == "RS256" else {
            throw ChatGPTError.invalidIdentity
        }
        let (data, response) = try await URLSession.shared.data(from: URL(string: "\(ChatGPTAPI.issuer)/.well-known/jwks.json")!)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let jwks = try? decoder.decode(JWKS.self, from: data),
              let key = jwks.keys.first(where: {
                  $0.kid == header.kid && $0.kty == "RSA" && ($0.use == nil || $0.use == "sig")
                      && ($0.alg == nil || $0.alg == "RS256")
              }),
              let n = key.n.flatMap(Data.init(base64URL:)), let e = key.e.flatMap(Data.init(base64URL:)),
              let publicKey = SecKeyCreateWithData(
                  der(tag: 0x30, value: derInteger(n) + derInteger(e)) as CFData,
                  [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary,
                  nil
              ),
              SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256,
                                    Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil),
              let identity = try? decoder.decode(Self.self, from: payloadData) else {
            throw ChatGPTError.invalidIdentity
        }
        let now = Date.now.timeIntervalSince1970
        guard identity.issuer == ChatGPTAPI.issuer, identity.audience.contains(clientID),
              identity.audience.count == 1 || identity.authorizedParty == clientID,
              identity.authorizedParty == nil || identity.authorizedParty == clientID,
              identity.expires > now - 5, identity.issuedAt <= now + 5,
              identity.nonce == nonce, !identity.subject.isEmpty else { throw ChatGPTError.invalidIdentity }

        if let expected = identity.accessTokenHash {
            guard let accessToken,
                  Data(SHA256.hash(data: Data(accessToken.utf8)).prefix(16)).base64URL == expected else {
                throw ChatGPTError.invalidIdentity
            }
        }
        return identity
    }

    private static func derInteger(_ value: Data) -> Data {
        var value = Data(value.drop(while: { $0 == 0 }))
        if value.isEmpty || (value.first ?? 0) >= 0x80 { value.insert(0, at: 0) }
        return der(tag: 0x02, value: value)
    }

    private static func der(tag: UInt8, value: Data) -> Data {
        var result = Data([tag])
        if value.count < 128 {
            result.append(UInt8(value.count))
        } else {
            var length = value.count
            var bytes: [UInt8] = []
            while length != 0 {
                bytes.insert(UInt8(truncatingIfNeeded: length), at: 0)
                length >>= 8
            }
            result.append(0x80 | UInt8(bytes.count))
            result.append(contentsOf: bytes)
        }
        result.append(value)
        return result
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL: String) {
        var base64 = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }
}

import AuthenticationServices
import Foundation
import Observation
import OSLog
import Security
import SwiftUI
import UIKit

struct ChatGPTCredential: Codable, Sendable {
    let clientID: String
    let subject: String
    let email: String?
    var idToken: String?
    var accessToken: String?
    var refreshToken: String?
    var scopes: Set<String>
    var expiresAt: Date

    var hasPlan: Bool {
        scopes.contains(ChatGPTSignIn.planScope) && scopes.contains(ChatGPTSignIn.invokeScope)
    }

    mutating func clearSession() {
        accessToken = nil
        refreshToken = nil
        scopes = []
        expiresAt = .distantPast
    }
}

/// Uses the account's ChatGPT plan through the public OAuth flow. There is no API-key path.
@MainActor
@Observable
final class ChatGPTAccount {
    static let shared = ChatGPTAccount()
    private static let log = Logger(subsystem: "org.example.mealdiary", category: "ChatGPTSignIn")

    private var credential: ChatGPTCredential?
    private var connectionRequiresSignIn = false
    private(set) var isSigningIn = false
    private(set) var storageError: String?
    @ObservationIgnored private var refreshTask: Task<ChatGPTCredential, any Error>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var modelCatalog: (models: [ChatGPTAPI.Model], expires: Date)?

    init() {
        loadCredential()
    }

    var isConnected: Bool {
        guard let credential, !connectionRequiresSignIn, credential.hasPlan else { return false }
        return credential.refreshToken != nil || credential.expiresAt > .now
    }

    var accountLabel: String? { credential?.email }

    func recheckConnection() {
        if credential == nil, storageError != nil { loadCredential() }
    }

    func signIn(differentAccount: Bool = false) async throws {
        guard !isSigningIn else { return }
        isSigningIn = true
        defer { isSigningIn = false }

        let signIn = ChatGPTSignIn()
        guard let listener = try? ChatGPTCallback(state: signIn.state) else {
            Self.log.error("Could not create the local sign-in listener")
            throw ChatGPTError.callbackUnavailable
        }
        let browser = try ChatGPTWebAuthentication.inActiveWindow()
        defer {
            browser.close()
            listener.cancel()
        }
        let port = try await listener.start()
        try Task.checkCancellation()
        let existing = differentAccount ? nil : credential
        try browser.start(url: signIn.url(port: port, hostID: hostID(), existing: existing)) { error in
            listener.browserEnded(error)
        }
        Self.log.notice("Opened the ChatGPT sign-in session")
        let response = try await listener.waitForCallback()
        Self.log.notice("Received the local sign-in callback")
        browser.close()
        try Task.checkCancellation()
        var account = try await signIn.complete(callback: response, port: port, existing: existing)
        try Task.checkCancellation()
        if !account.hasPlan { account.clearSession() }
        try replaceAccount(account)
        if !account.hasPlan { throw ChatGPTError.planPermissionRequired }
        Self.log.notice("Verified the ChatGPT account and plan permission")
    }

    func disconnect() throws {
        guard var account = credential else { return }
        account.clearSession()
        account.idToken = nil
        try replaceAccount(account)
    }

    func analyze(photos: [Data], text: String?, prompt: String, lookUpPhoto: Bool = false) async throws -> ChatGPTAPI.AnalysisResult {
        let inputGeneration = generation
        do {
            let token = try await accessToken()
            try checkAccount(inputGeneration)
            return try await analyze(photos: photos, text: text, prompt: prompt,
                                     lookUpPhoto: lookUpPhoto, token: token, generation: inputGeneration)
        } catch let error as ChatGPTError where error.needsSignIn {
            guard !connectionRequiresSignIn, credential?.hasPlan == true, generation == inputGeneration else {
                throw error
            }
            let token = try await accessToken(forceRefresh: true)
            try checkAccount(inputGeneration)
            do {
                return try await analyze(photos: photos, text: text, prompt: prompt,
                                         lookUpPhoto: lookUpPhoto, token: token, generation: inputGeneration)
            } catch ChatGPTError.signInRequired {
                invalidateSession()
                throw ChatGPTError.signInRequired
            }
        }
    }

    func findReferencePhoto(dish: String) async throws -> MealReferencePhoto? {
        let inputGeneration = generation
        let token = try await accessToken()
        try checkAccount(inputGeneration)
        let catalog = try await availableModels(token: token, generation: inputGeneration)
        let preferred = ["gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-sol"]
        let models = preferred.compactMap { slug in catalog.first { $0.slug == slug } }
        guard let model = models.first ?? catalog.first(where: {
            $0.inputModalities?.contains("text") != false
        }) else { throw ChatGPTError.noModel }
        let photo = try await ChatGPTAPI.findReferencePhoto(model: model, accessToken: token, dish: dish)
        try checkAccount(inputGeneration)
        return photo
    }

    private func availableModels(token: String, generation: Int) async throws -> [ChatGPTAPI.Model] {
        if let modelCatalog, modelCatalog.expires > .now { return modelCatalog.models }
        let catalog = try await ChatGPTAPI.models(accessToken: token)
        try checkAccount(generation)
        modelCatalog = (catalog, Date.now.addingTimeInterval(15 * 60))
        return catalog
    }

    private func analyze(photos: [Data], text: String?, prompt: String,
                         lookUpPhoto: Bool, token: String, generation: Int) async throws -> ChatGPTAPI.AnalysisResult {
        let catalog = try await availableModels(token: token, generation: generation)

        let eligible = catalog.filter { model in
            guard let inputModalities = model.inputModalities else {
                return photos.isEmpty || model.supportsVision != false
            }
            return inputModalities.contains("text") && (photos.isEmpty || inputModalities.contains("image"))
        }
        let preferred = ["gpt-6.2-sol", "gpt-6.1-sol", "gpt-6-sol", "gpt-6-luna", "gpt-6-astra", "gpt-5.5", "gpt-5.4"]
        let prioritized = preferred.compactMap { slug in eligible.first { $0.slug == slug } }
        let models = prioritized + eligible.filter { !preferred.contains($0.slug) }

        func attempt(using models: [ChatGPTAPI.Model], webSearch: Bool) async throws -> ChatGPTAPI.AnalysisResult {
            for model in models {
                try Task.checkCancellation()
                try checkAccount(generation)
                do {
                    let analysis = try await ChatGPTAPI.analyze(model: model, accessToken: token,
                                                               photos: photos, text: text, prompt: prompt,
                                                               webSearch: webSearch, lookUpPhoto: lookUpPhoto && webSearch)
                    try checkAccount(generation)
                    return analysis
                } catch ChatGPTError.service(_, let code, _, _) where code == "model_not_found"
                    || code == "unsupported_image" || (!webSearch && code == "subscription_sharing_unsupported_capability") {
                    // The account catalog can contain text-only models without declaring their input modalities.
                    continue
                }
            }
            throw ChatGPTError.noModel
        }

        do {
            return try await attempt(using: models, webSearch: true)
        } catch where ChatGPTAPI.canRetryWithoutSearch(error) {
            // Prefer the standard model used before the web search path was introduced.
            let standard = models.filter { $0.slug == "gpt-6.1-sol" }
            return try await attempt(using: standard + models.filter { $0.slug != "gpt-6.1-sol" }, webSearch: false)
        }
    }

    private func accessToken(forceRefresh: Bool = false) async throws -> String {
        if credential == nil { loadCredential() }
        guard let credential, !connectionRequiresSignIn else { throw ChatGPTError.signInRequired }
        guard credential.hasPlan else { throw ChatGPTError.planPermissionRequired }
        if !forceRefresh, let token = credential.accessToken, credential.expiresAt.timeIntervalSinceNow > 60 {
            return token
        }
        guard credential.refreshToken != nil else {
            if !forceRefresh, let token = credential.accessToken, credential.expiresAt > .now { return token }
            invalidateSession()
            throw ChatGPTError.signInRequired
        }

        let inputGeneration = generation
        if let refreshTask { return try await refreshedToken(from: refreshTask, generation: inputGeneration) }
        let task = Task {
            let refreshed = try await ChatGPTSignIn.refresh(credential)
            try checkAccount(inputGeneration, requireCurrentTask: false)
            // The response may rotate the refresh token. Save the entire set before releasing awaiters.
            try ChatGPTKeychain.write(refreshed)
            self.credential = refreshed
            return refreshed
        }
        refreshTask = task
        defer {
            if generation == inputGeneration { refreshTask = nil }
        }
        do {
            return try await refreshedToken(from: task, generation: inputGeneration)
        } catch ChatGPTError.signInRequired {
            if generation == inputGeneration { invalidateSession() }
            throw ChatGPTError.signInRequired
        }
    }

    private func refreshedToken(from task: Task<ChatGPTCredential, any Error>, generation: Int) async throws -> String {
        let refreshed = try await task.value
        try checkAccount(generation)
        guard refreshed.hasPlan else { throw ChatGPTError.planPermissionRequired }
        guard let token = refreshed.accessToken else { throw ChatGPTError.signInRequired }
        return token
    }

    private func loadCredential() {
        do {
            credential = try ChatGPTKeychain.read()
            storageError = nil
        } catch {
            storageError = error.localizedDescription
        }
    }

    private func replaceAccount(_ account: ChatGPTCredential) throws {
        try ChatGPTKeychain.write(account)
        generation += 1
        refreshTask?.cancel()
        refreshTask = nil
        credential = account
        modelCatalog = nil
        connectionRequiresSignIn = false
        storageError = nil
    }

    private func checkAccount(_ expectedGeneration: Int, requireCurrentTask: Bool = true) throws {
        if requireCurrentTask { try Task.checkCancellation() }
        guard generation == expectedGeneration else { throw CancellationError() }
    }

    private func invalidateSession() {
        if var credential {
            credential.clearSession()
            do { try replaceAccount(credential) }
            catch { storageError = error.localizedDescription }
        }
        connectionRequiresSignIn = true
    }

    private func hostID() -> String {
        let key = "chatgpt.localHostID"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let next = "urn:uuid:" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(next, forKey: key)
        return next
    }
}

private enum ChatGPTKeychain {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.example.mealdiary.ChatGPT",
            kSecAttrAccount as String: "active-registration"
        ]
    }

    static func read() throws -> ChatGPTCredential? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw ChatGPTError.keychain(status) }
        return try JSONDecoder().decode(ChatGPTCredential.self, from: data)
    }

    static func write(_ credential: ChatGPTCredential) throws {
        let data = try JSONEncoder().encode(credential)
        let contents = [kSecValueData as String: data]
        let updated = SecItemUpdate(query as CFDictionary, contents as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw ChatGPTError.keychain(updated) }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw ChatGPTError.keychain(added) }
    }
}

struct ChatGPTPlanRow: View {
    private let account = ChatGPTAccount.shared
    @State private var error: String?
    @State private var confirmingDisconnect = false
    @AppStorage("chatgpt.hasExplainedPlan") private var hasExplainedPlan = false

    var body: some View {
        Toggle(isOn: Binding(get: { account.isConnected }, set: { enabled in
            if enabled { signIn() }
            else { confirmingDisconnect = true }
        })) {
            VStack(alignment: .leading, spacing: 4) {
                Text("ChatGPT Plan")
                if let status = error ?? account.storageError {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                } else if account.isSigningIn {
                    Text("Connecting…").font(.footnote).foregroundStyle(.secondary)
                } else if account.isConnected, let label = account.accountLabel {
                    Text(label).font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("Estimates calories and nutrients").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .tint(.green)
        .disabled(account.isSigningIn)
        .confirmationDialog("Disconnect ChatGPT?", isPresented: $confirmingDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) {
                error = nil
                do { try account.disconnect() }
                catch { self.error = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You’ll be signed out of ChatGPT in Nom! Your diary will stay on this iPhone.")
        }
        .task { account.recheckConnection() }
    }

    private func signIn() {
        error = nil
        Task {
            do {
                try await account.signIn()
                if account.isConnected { hasExplainedPlan = true }
            } catch let error as ChatGPTError {
                self.error = error.localizedDescription
            } catch let error as URLError {
                self.error = "Couldn't finish ChatGPT sign-in. Check your connection and try again (\(error.code.rawValue))."
            } catch {
                self.error = "Couldn't finish ChatGPT sign-in. Please try again."
            }
        }
    }
}

@MainActor
private final class ChatGPTWebAuthentication: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let anchor: ASPresentationAnchor
    private var session: ASWebAuthenticationSession?

    static func inActiveWindow() throws -> ChatGPTWebAuthentication {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .filter({ $0.activationState == .foregroundActive })
            .compactMap(\.keyWindow)
            .first else { throw ChatGPTError.browserUnavailable }
        return ChatGPTWebAuthentication(anchor: window)
    }

    private init(anchor: ASPresentationAnchor) {
        self.anchor = anchor
        super.init()
    }

    func start(url: URL, onEnded: @escaping @MainActor (ChatGPTError) -> Void) throws {
        // The browser remains open while the real HTTP callback reaches the local listener.
        // The app dismisses the session only after accepting a callback with matching OAuth state.
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme("mealdiary-example")) { [weak self] _, error in
            let wasCanceled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
            Task { @MainActor in
                guard let self, self.session != nil else { return }
                self.session = nil
                onEnded(wasCanceled ? .signInCancelled : .callbackUnavailable)
            }
        }
        session.presentationContextProvider = self
        self.session = session
        guard session.start() else {
            self.session = nil
            throw ChatGPTError.browserUnavailable
        }
    }

    func close() {
        let active = session
        session = nil
        active?.cancel()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }
}

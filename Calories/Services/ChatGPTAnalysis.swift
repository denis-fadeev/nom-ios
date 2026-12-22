import Foundation
import Security

enum ChatGPTError: LocalizedError {
    case signInRequired
    case planPermissionRequired
    case signInCancelled
    case signInDeclined(String?)
    case browserUnavailable
    case callbackUnavailable
    case invalidIdentity
    case keychain(OSStatus)
    case invalidInput
    case noModel
    case incomplete
    case refused
    case service(status: Int, code: String?, requestID: String?, parameter: String? = nil)

    var needsSignIn: Bool {
        switch self {
        case .signInRequired, .planPermissionRequired: true
        default: false
        }
    }

    var isRetryable: Bool {
        switch self {
        case .incomplete: true
        case .service(let status, let code, _, _):
            code != "subscription_sharing_usage_limit_exceeded" && (status == 408 || status >= 500)
        default: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .signInRequired: "Connect your ChatGPT account in Nom! Settings to analyze meals."
        case .planPermissionRequired: "Allow Nom! to use your ChatGPT plan in Settings."
        case .signInCancelled: "The ChatGPT sign-in window closed. Tap Continue with ChatGPT to try again."
        case .signInDeclined(let code):
            if let code {
                "ChatGPT couldn't authorize Nom! (\(code)). Check that the account can share its ChatGPT plan."
            } else {
                "ChatGPT couldn't authorize Nom! Check that the account can share its ChatGPT plan."
            }
        case .browserUnavailable: "Couldn't open the ChatGPT sign-in window. Return to Nom! Settings and try again."
        case .callbackUnavailable: "Couldn't return from ChatGPT sign-in. Close the sign-in window and try again."
        case .invalidIdentity: "Couldn't verify the ChatGPT sign-in. Please try again."
        case .keychain: "Couldn't access your ChatGPT connection. Unlock your iPhone and try again."
        case .invalidInput: "Add a photo or describe the meal."
        case .noModel: "No model available on your ChatGPT plan could analyze this input."
        case .incomplete: "ChatGPT didn't finish the analysis. Try again."
        case .refused: "ChatGPT couldn't analyze this meal. Try a different photo or a description."
        case .service(let status, let code, let requestID, _):
            serviceMessage(status: status, code: code, requestID: requestID)
        }
    }

    private func serviceMessage(status: Int, code: String?, requestID: String?) -> String {
        switch (status, code) {
        case (_, "subscription_sharing_usage_limit_exceeded"), (429, _):
            return "ChatGPT usage limit reached. Try again when your limit resets."
        case (_, "subscription_sharing_user_not_eligible"):
            return "The selected ChatGPT plan or workspace doesn't allow Nom! to use its plan."
        case (_, "chatpass_v2_scope_not_authorized"), (_, "chatpass_v2_invalid_authorization_context"):
            return "ChatGPT didn't authorize this request. Check access for Nom! in ChatGPT Settings."
        case (403, _):
            return "ChatGPT couldn't provide access from this account, workspace, or region."
        default:
            if let requestID {
                return "ChatGPT couldn't complete the request (\(status), request \(requestID))."
            }
            return "ChatGPT couldn't complete the request (\(status))."
        }
    }
}

enum ChatGPTAPI {
    static let resource = "https://api.openai.com/v1"
    static let issuer = "https://auth.openai.com"

    struct Model: Decodable, Sendable {
        let slug: String
        let visibility: String?
        let inputModalities: [String]?
        let supportsVision: Bool?

        private enum CodingKeys: String, CodingKey {
            case slug, visibility
            case inputModalities = "input_modalities"
            case supportsVision = "supports_vision"
        }
    }

    private struct Catalog: Decodable { let models: [Model] }

    struct AnalysisResult: Sendable {
        let json: String
        let sources: [MealAnalysis.Source]
        let meal: MealAnalysis
        let referencePhoto: MealReferencePhoto?

        init(json: String, sources: [MealAnalysis.Source], referencePhoto: MealReferencePhoto? = nil) throws {
            self.meal = try MealAnalysis.decode(json)
            self.json = json
            self.sources = sources
            self.referencePhoto = referencePhoto
        }
    }

    struct Response: Decodable {
        let error: Detail?
        let output: [Output]?

        struct Detail: Decodable {
            let code: String?
            let param: String?
        }

        struct Output: Decodable {
            let type: String
            let phase: String?
            let content: [Content]?
            let results: [ImageResult]?

            struct ImageResult: Decodable {
                let image_url: String?
                let thumbnail_url: String?
                let source_url: String?
                let url: String?
            }

            struct Content: Decodable {
                let type: String
                let text: String?
                let annotations: [Annotation]?

                struct Annotation: Decodable {
                    let type: String
                    let url: String?
                    let title: String?
                }
            }
        }

        private var finalMessage: Output? {
            output?.last { $0.type == "message" && $0.phase == "final_answer" }
                ?? output?.last { $0.type == "message" && $0.phase != "commentary" }
        }

        func selectedReferencePhoto() throws -> MealReferencePhoto? {
            let text = finalMessage?.content?.filter { $0.type == "output_text" }
                .compactMap(\.text).joined() ?? ""
            guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start <= end,
                  let object = try JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any],
                  let value = object["reference_photo_url"] else { throw ChatGPTError.incomplete }
            if value is NSNull { return nil }
            guard let address = value as? String, let candidate = photoSelected(at: address) else {
                throw ChatGPTError.incomplete
            }
            return candidate
        }

        private func photoSelected(at address: String) -> MealReferencePhoto? {
            guard let candidate = MealReferencePhoto(address: address) else { return nil }
            let results = output?.flatMap { $0.results ?? [] } ?? []
            let match = results.first { image in
                [image.image_url, image.thumbnail_url, image.source_url, image.url].compactMap { $0 }.contains {
                    MealReferencePhoto(address: $0)?.filename == candidate.filename
                }
            }
            return candidate.matchingThumbnail(match?.thumbnail_url)
        }

        func mealAnalysis(fallbackText: String = "", lookUpPhoto: Bool = false) throws -> AnalysisResult {
            let message = finalMessage
            if message?.content?.contains(where: { $0.type == "refusal" }) == true {
                throw ChatGPTError.refused
            }
            let parts = message?.content?.filter { $0.type == "output_text" } ?? []
            let text = parts.compactMap(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            var json = text.isEmpty ? fallbackText.trimmingCharacters(in: .whitespacesAndNewlines) : text
            guard !json.isEmpty else { throw ChatGPTError.incomplete }

            var urls = Set<URL>()
            let annotations = parts.flatMap { $0.annotations ?? [] }
            var sources: [MealAnalysis.Source] = []
            for annotation in annotations where annotation.type == "url_citation" {
                guard let url = annotation.url, let source = MealAnalysis.Source(url: url, title: annotation.title),
                      urls.insert(source.url).inserted else { continue }
                sources.append(source)
            }
            var referencePhoto: MealReferencePhoto?
            if lookUpPhoto, var root = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
               let value = root.removeValue(forKey: "reference_photo_url") {
                json = String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self)
                if let address = value as? String { referencePhoto = photoSelected(at: address) }
            }
            return try AnalysisResult(json: json, sources: sources, referencePhoto: referencePhoto)
        }
    }

    private struct Event: Decodable {
        let type: String
        let output_index: Int?
        let delta: String?
        let text: String?
        let code: String?
        let param: String?
        let response: Response?
    }

    static func models(accessToken: String) async throws -> [Model] {
        let request = request(path: "models", accessToken: accessToken)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ChatGPTError.incomplete }
        guard (200..<300).contains(response.statusCode) else { throw error(response, data: data) }
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        return catalog.models.filter { $0.visibility == "list" }
    }

    static func analyze(model: Model, accessToken: String, photos: [Data], text: String?, prompt: String,
                        webSearch: Bool, lookUpPhoto: Bool) async throws -> AnalysisResult {
        guard webSearch else {
            return try await requestAnalysis(model: model, accessToken: accessToken, photos: photos,
                                             text: text, prompt: prompt, webSearch: false)
        }
        return try await withThrowingTaskGroup(of: AnalysisResult.self) { group in
            group.addTask {
                do {
                    return try await requestAnalysis(model: model, accessToken: accessToken, photos: photos,
                                                     text: text, prompt: prompt, webSearch: true,
                                                     lookUpPhoto: lookUpPhoto, imageSearch: lookUpPhoto)
                } catch where lookUpPhoto && rejectsImageSearch(error) {
                    return try await requestAnalysis(model: model, accessToken: accessToken, photos: photos,
                                                     text: text, prompt: prompt, webSearch: true,
                                                     lookUpPhoto: true)
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(20))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw ChatGPTError.incomplete }
            return result
        }
    }

    static func findReferencePhoto(model: Model, accessToken: String, dish: String) async throws -> MealReferencePhoto? {
        do {
            if let selected = try await requestReferencePhoto(model: model, accessToken: accessToken,
                                                              dish: dish, imageSearch: true) { return selected }
        } catch where rejectsImageSearch(error) || canRetryWithoutSearch(error) || error is DecodingError {
            // Accounts without image search can still choose a Commons file with text web search.
        }
        return try await requestReferencePhoto(model: model, accessToken: accessToken, dish: dish, imageSearch: false)
    }

    private static func requestReferencePhoto(model: Model, accessToken: String, dish: String,
                                              imageSearch: Bool) async throws -> MealReferencePhoto? {
        var request = request(path: "responses", accessToken: accessToken)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "model": model.slug,
            "input": "Dish to illustrate: " + dish,
            "instructions": photoSearchInstructions + "\nReturn only JSON with the key reference_photo_url (a URL string or null).",
            "tools": [webSearchTool(imageSearch: imageSearch)],
            "max_output_tokens": 800,
            "store": false
        ]
        if imageSearch { body["include"] = ["web_search_call.results"] }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ChatGPTError.incomplete }
        guard (200..<300).contains(response.statusCode) else { throw error(response, data: data) }
        return try JSONDecoder().decode(Response.self, from: data).selectedReferencePhoto()
    }

    private static func webSearchTool(imageSearch: Bool) -> [String: Any] {
        var tool: [String: Any] = ["type": "web_search", "search_context_size": "low"]
        if imageSearch {
            tool["search_content_types"] = ["image", "text"]
            tool["image_settings"] = ["max_results": 3, "caption": true]
        }
        return tool
    }

    private static func rejectsImageSearch(_ error: Error) -> Bool {
        guard case ChatGPTError.service(let status, let code, _, let parameter) = error else { return false }
        return status == 400 || (status == 403 && (parameter?.hasPrefix("tools") == true
            || code == "subscription_sharing_unsupported_capability"))
    }

    static func canRetryWithoutSearch(_ error: Error) -> Bool {
        switch error {
        case ChatGPTError.incomplete, ChatGPTError.refused, ChatGPTError.noModel, MealImportError.invalid:
            return true
        case let error as URLError:
            return error.code == .timedOut
        case ChatGPTError.service(let status, let code, _, let parameter):
            if code == "subscription_sharing_usage_unavailable" || code == "subscription_sharing_user_unavailable"
                || code == "subscription_sharing_usage_limit_exceeded" {
                return false
            }
            return status == 400 || status == 408 || status >= 500
                || (status == 403 && parameter?.hasPrefix("tools") == true)
        default:
            return false
        }
    }

    private static func requestAnalysis(model: Model, accessToken: String, photos: [Data], text: String?,
                                        prompt: String, webSearch: Bool, lookUpPhoto: Bool = false,
                                        imageSearch: Bool = false) async throws -> AnalysisResult {
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !photos.isEmpty || text?.isEmpty == false else { throw ChatGPTError.invalidInput }

        var content: [[String: String]] = []
        if let text, !text.isEmpty {
            content.append(["type": "input_text", "text": text])
        }
        for photo in photos {
            content.append([
                "type": "input_image",
                "image_url": "data:image/jpeg;base64," + photo.base64EncodedString(),
                "detail": "auto"
            ])
        }
        var request = request(path: "responses", accessToken: accessToken)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        var body: [String: Any] = [
            "model": model.slug,
            "input": [["role": "user", "content": content]],
            "instructions": prompt,
            "store": false,
            "stream": true
        ]
        if webSearch {
            if model.slug == "gpt-6.2-sol" || model.slug == "gpt-6.1-sol" {
                body["reasoning"] = ["effort": "medium"]
            }
            if imageSearch { body["include"] = ["web_search_call.results"] }
            body["tools"] = [webSearchTool(imageSearch: imageSearch)]
            let region = Locale.autoupdatingCurrent.region?.identifier ?? "unknown"
            let photoInstructions = lookUpPhoto ? "\n\n" + referencePhotoInstructions : ""
            body["instructions"] = prompt + "\n\n" + webSearchInstructions + "\nDevice region hint: " + region + photoInstructions
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw ChatGPTError.incomplete }
        guard (200..<300).contains(response.statusCode) else {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count == 32_768 { break }
            }
            throw error(response, data: data)
        }

        let decoder = JSONDecoder()
        var lineBytes = Data()
        var eventData = Data()
        var streamedText = ""
        var lastTextIndex = 0
        for try await byte in bytes {
            // A blank line ends an SSE event. Foundation's line sequence can omit blank lines.
            if byte != 0x0A {
                lineBytes.append(byte)
                guard lineBytes.count <= 2_097_152 else { throw ChatGPTError.incomplete }
                continue
            }
            try Task.checkCancellation()
            if lineBytes.last == 0x0D { lineBytes.removeLast() }
            let line = String(decoding: lineBytes, as: UTF8.self)
            lineBytes.removeAll(keepingCapacity: true)
            if line.hasPrefix("data:") {
                var field = line.dropFirst(5)
                if field.first == " " { field.removeFirst() }
                if !eventData.isEmpty { eventData.append(0x0A) }
                eventData.append(contentsOf: field.utf8)
                guard eventData.count <= 2_097_152 else { throw ChatGPTError.incomplete }
                continue
            }
            guard line.isEmpty, !eventData.isEmpty else { continue }
            if eventData == Data("[DONE]".utf8) { break }
            let event = try? decoder.decode(Event.self, from: eventData)
            eventData.removeAll(keepingCapacity: true)
            guard let event else { continue }
            switch event.type {
            case "response.output_text.delta", "response.output_text.done":
                let index = event.output_index ?? 0
                guard index >= lastTextIndex else { continue }
                if index > lastTextIndex {
                    lastTextIndex = index
                    streamedText = ""
                }
                if let text = event.text, event.type == "response.output_text.done" {
                    streamedText = text
                } else if let delta = event.delta {
                    streamedText += delta
                }
                guard streamedText.utf8.count <= 32_768 else { throw ChatGPTError.incomplete }
            case "response.refusal.delta", "response.refusal.done":
                throw ChatGPTError.refused
            case "response.failed", "error":
                let code = event.response?.error?.code ?? event.code
                let parameter = event.response?.error?.param ?? event.param
                throw serviceError(status: eventStatus(for: code), code: code, parameter: parameter, response: response)
            case "response.incomplete":
                throw ChatGPTError.incomplete
            case "response.completed":
                let completed = event.response ?? Response(error: nil, output: nil)
                return try completed.mealAnalysis(fallbackText: streamedText, lookUpPhoto: lookUpPhoto)
            default:
                break
            }
        }
        throw ChatGPTError.incomplete
    }

    private static let webSearchInstructions = """
    Use one targeted web search when the input clearly identifies an exact item from a named restaurant or a branded commercial product and its nutrition is not supplied. Prefer the manufacturer's or restaurant's official nutrition data for the exact item, variant and market. The meal's stated country, currency and other market evidence take priority over the device region hint. Verify the serving basis, and prefer the published per-item value for one whole item. If a matching official result is not readily available, give an estimate and say so briefly. Use a web citation in the summary for any nutrition value taken from the web, keeping the response valid JSON. Search only for public product and restaurant information. Keep personal details, order numbers and addresses out of search queries. For ordinary unbranded meals, estimate from the supplied input without searching.
    """

    private static let photoSearchInstructions = """
    Use web search to choose a freely licensed Wikimedia Commons photograph for the dish. Use only the generic dish name and omit personal details. Compare results using their images or available captions and file descriptions. Prefer the exact dish, or a visually similar prepared dish with the same main ingredients if there is no exact match. Ignore illustrations, logos, menus, photos only showing uncooked ingredients, and unrelated dishes. Return the chosen result's Commons File: page URL or its direct Wikimedia image or thumbnail URL. Return null when there is no credible result, and never invent a URL.
    """

    private static let referencePhotoInstructions = """
    The following exception applies only to finding a reference photograph for this text-only meal. After the estimate, choose a reference photo. Do not use it to determine ingredients, portions or nutrition.
    \(photoSearchInstructions)
    Add one optional top-level key, "reference_photo_url", to the same JSON object. Keep the meal nutrition fields and structure unchanged.
    """

    private static func request(path: String, accessToken: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "\(resource)/\(path)")!)
        request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        return request
    }

    private static func error(_ response: HTTPURLResponse, data: Data) -> ChatGPTError {
        let detail = (try? JSONDecoder().decode(Response.self, from: data))?.error
        return serviceError(status: response.statusCode, code: detail?.code, parameter: detail?.param, response: response)
    }

    private static func serviceError(status: Int, code: String?, parameter: String?, response: HTTPURLResponse) -> ChatGPTError {
        if status == 401 || code == "subscription_sharing_invalid_user" { return .signInRequired }
        let requestID = response.value(forHTTPHeaderField: "x-request-id")
            ?? response.value(forHTTPHeaderField: "openai-request-id")
        return .service(status: status, code: code, requestID: requestID, parameter: parameter)
    }

    private static func eventStatus(for code: String?) -> Int {
        switch code {
        case "subscription_sharing_usage_limit_exceeded": 429
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable": 503
        case "subscription_sharing_invalid_user": 401
        case "subscription_sharing_user_not_eligible", "subscription_sharing_route_not_supported",
             "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context": 403
        case "subscription_sharing_unsupported_capability", "invalid_request_error", "unsupported_parameter",
             "unsupported_value", "invalid_value": 400
        default: 502
        }
    }
}

import Foundation

struct MealReferencePhoto: Codable, Sendable {
    struct Credit: Codable, Sendable {
        let page: URL
        let author: String?
        let license: String
        let licenseURL: URL
    }

    typealias Download = (data: Data, credit: Credit)

    let filename: String
    let directURL: URL?

    init?(address: String) {
        guard address.utf8.count <= 2_048, let url = URL(string: address),
              Self.isPublicHTTPS(url) else { return nil }

        if url.host == "commons.wikimedia.org", url.path.hasPrefix("/wiki/File:") {
            self.filename = String(url.path.dropFirst("/wiki/File:".count)).replacingOccurrences(of: " ", with: "_")
            self.directURL = nil
        } else if ["upload.wikimedia.org", "thumb.wikimedia.org"].contains(url.host ?? ""),
                  url.path.hasPrefix("/wikipedia/commons/") {
            let path = url.pathComponents
            let isThumbnail = path.count == 8 && path[3] == "thumb"
            guard isThumbnail || path.count == 6 else { return nil }
            self.filename = isThumbnail ? path[6] : url.lastPathComponent
            self.directURL = url
        } else {
            return nil
        }

        guard !filename.contains("/"), filename.count <= 250,
              ["jpg", "jpeg", "png", "webp"].contains((filename as NSString).pathExtension.lowercased()) else { return nil }
    }

    func matchingThumbnail(_ address: String?) -> Self {
        guard let address, let thumbnail = Self(address: address), thumbnail.filename == filename,
              thumbnail.directURL?.path.hasPrefix("/wikipedia/commons/thumb/") == true else { return self }
        return thumbnail
    }

    func download(capturedAt: Date) async throws -> Download? {
        let pages = try await Self.lookup([.init(name: "titles", value: "File:" + filename)])
        guard let info = pages.first?.imageinfo?.first else { return nil }
        return try await Self.download(info, capturedAt: capturedAt, fallback: self)
    }

    private static func lookup(_ query: [URLQueryItem]) async throws -> [CommonsResponse.Page] {
        var api = URLComponents()
        api.scheme = "https"
        api.host = "commons.wikimedia.org"
        api.path = "/w/api.php"
        api.queryItems = query + [
            .init(name: "action", value: "query"), .init(name: "prop", value: "imageinfo"),
            .init(name: "format", value: "json"), .init(name: "formatversion", value: "2"),
            .init(name: "iiprop", value: "url|extmetadata"), .init(name: "iiurlwidth", value: "330"),
            .init(name: "iiextmetadatafilter", value: "Artist|Attribution|LicenseShortName|LicenseUrl|AttributionRequired")
        ]
        guard let apiURL = api.url else { throw URLError(.badURL) }
        let response = try JSONDecoder().decode(CommonsResponse.self, from: await fetch(apiURL, maxBytes: 128 * 1_024))
        guard response.error == nil else { throw URLError(.badServerResponse) }
        return response.query?.pages ?? []
    }

    private static func download(_ info: CommonsResponse.ImageInfo, capturedAt: Date,
                                 fallback: Self? = nil) async throws -> Download? {
        guard let credit = info.credit, let original = Self(address: info.url),
              fallback == nil || fallback?.filename == original.filename else { return nil }
        let candidates = [info.thumburl.flatMap(Self.init(address:)), fallback, original]
        var attempted: Set<URL> = []
        var lastError: Error?
        for candidate in candidates.compactMap({ $0 }) where candidate.filename == original.filename {
            guard let imageURL = candidate.directURL, attempted.insert(imageURL).inserted else { continue }
            do {
                let bytes = try await fetch(imageURL, maxBytes: 4 * 1_024 * 1_024, imageOnly: true)
                let attachment = try PhotoAttachment.prepare(data: bytes, filename: original.filename,
                                                             capturedAt: capturedAt, maxPixelSize: 330)
                return (attachment.thumbnail, credit)
            } catch {
                try Task.checkCancellation()
                lastError = error
            }
        }
        if let lastError { throw lastError }
        return nil
    }

    private static func isPublicHTTPS(_ url: URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    private static func fetch(_ url: URL, maxBytes: Int, imageOnly: Bool = false) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 7)
        request.setValue("Calories/0.1 (iOS meal diary)", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await URLSession.shared.bytes(for: request, delegate: NoRedirects())
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.expectedContentLength <= Int64(maxBytes),
              !imageOnly || response.mimeType?.hasPrefix("image/") == true else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maxBytes else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private struct CommonsResponse: Decodable {
        struct Query: Decodable { let pages: [Page] }
        struct Page: Decodable { let imageinfo: [ImageInfo]? }
        struct ErrorDetails: Decodable { let code: String }
        struct ImageInfo: Decodable {
            struct Metadata: Decodable { let value: String }
            let url: String
            let thumburl: String?
            let descriptionurl: URL
            let extmetadata: [String: Metadata]

            var credit: Credit? {
                guard let license = extmetadata["LicenseShortName"]?.value,
                      let licenseAddress = extmetadata["LicenseUrl"]?.value,
                      let licenseURL = URL(string: licenseAddress.replacingOccurrences(of: "http://", with: "https://")),
                      licenseURL.host == "creativecommons.org", isPublicHTTPS(licenseURL),
                      descriptionurl.host == "commons.wikimedia.org", isPublicHTTPS(descriptionurl) else { return nil }
                let needsAuthor = licenseURL.path.hasPrefix("/licenses/by/") || licenseURL.path.hasPrefix("/licenses/by-sa/")
                guard needsAuthor || licenseURL.path.hasPrefix("/publicdomain/") else { return nil }
                let author = (extmetadata["Attribution"] ?? extmetadata["Artist"])?.value
                    .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if needsAuthor || extmetadata["AttributionRequired"]?.value == "true" {
                    guard let author, !author.isEmpty else { return nil }
                }
                return Credit(page: descriptionurl, author: author, license: license, licenseURL: licenseURL)
            }
        }
        let query: Query?
        let error: ErrorDetails?
    }
}

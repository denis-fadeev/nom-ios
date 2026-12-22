import Foundation

struct AppRelease: Decodable {
    let build: Int
    static let site = URL(string: "https://nom.fadeev.fun")!
    static let installed = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0

    static func fetch() async throws -> Int {
        let request = URLRequest(url: site.appending(path: "version.json"),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(Self.self, from: data).build
    }
}

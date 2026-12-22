import Foundation

/// A short-lived transfer, separate from the diary. Reading consumes the file.
@MainActor
struct MealInputHandoff {
    struct Payload: Codable {
        let data: Data
        let isPhoto: Bool
        let expiresAt: Date
    }

    let directory: URL

    func save(data: Data, isPhoto: Bool, now: Date = .now) throws -> String {
        purgeExpired(now: now)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let requestID = UUID().uuidString
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let payload = Payload(data: data, isPhoto: isPhoto, expiresAt: now.addingTimeInterval(300))
        try encoder.encode(payload).write(to: fileURL(requestID: requestID),
                                          options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return requestID
    }

    func consume(requestID: String, now: Date = .now) throws -> Payload {
        let url = try fileURL(requestID: requestID)
        defer { try? FileManager.default.removeItem(at: url) }
        guard let data = try? Data(contentsOf: url),
              let payload = try? PropertyListDecoder().decode(Payload.self, from: data),
              payload.expiresAt > now, !payload.data.isEmpty else {
            throw MealImportError.invalid("This meal input has expired or was already used. Open Nom! and submit it again.")
        }
        return payload
    }

    func remove(requestID: String) {
        guard let url = try? fileURL(requestID: requestID) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func purgeExpired(now: Date = .now) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory,
                     includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "plist" {
            guard UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil else { continue }
            if let data = try? Data(contentsOf: file),
               let payload = try? PropertyListDecoder().decode(Payload.self, from: data),
               payload.expiresAt > now { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func fileURL(requestID: String) throws -> URL {
        guard let id = UUID(uuidString: requestID) else {
            throw MealImportError.invalid("Invalid meal input. Open Nom! and submit it again.")
        }
        return directory.appendingPathComponent(id.uuidString).appendingPathExtension("plist")
    }
}

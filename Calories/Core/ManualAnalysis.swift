import Foundation
import UIKit

/// Only a random, one-use identifier is passed in the launch URL.
@MainActor
enum ManualAnalysis {
    enum InputMode: String { case text, photo }

    static let shortcutName = "Calories"
    static let handoffPrefix = "calories-handoff:"
    static let handoff = MealInputHandoff(directory: FileManager.default.temporaryDirectory
        .appendingPathComponent("ManualMealHandoff", isDirectory: true))

    static func launchURL(for mode: InputMode, requestID: String) -> URL {
        var url = URLComponents()
        url.scheme = "shortcuts"
        url.host = "x-callback-url"
        url.path = "/run-shortcut"
        url.queryItems = [
            URLQueryItem(name: "name", value: shortcutName),
            URLQueryItem(name: "input", value: "text"),
            URLQueryItem(name: "text", value: handoffPrefix + requestID),
            URLQueryItem(name: "x-success", value: "mealdiary-example://manual/success?request=\(requestID)"),
            URLQueryItem(name: "x-error", value: "mealdiary-example://manual/error?entry=\(mode.rawValue)&request=\(requestID)"),
            URLQueryItem(name: "x-cancel", value: "mealdiary-example://manual/cancel?request=\(requestID)")
        ]
        return url.url!
    }

    static func prepareHandoff(text: String) throws -> String {
        guard text.count <= 4_000, text.utf8.count <= 20_000,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MealImportError.invalid("Enter a description of up to 4,000 characters.")
        }
        return try handoff.save(data: Data(text.utf8), isPhoto: false)
    }

    static func prepareHandoff(photo: Data) throws -> String {
        guard !photo.isEmpty, photo.count <= 50 * 1024 * 1024, UIImage(data: photo) != nil else {
            throw MealImportError.invalid("Couldn't open the photo. Please choose another image.")
        }
        return try handoff.save(data: photo, isPhoto: true)
    }

    static func clearHandoff(requestID: String) {
        handoff.remove(requestID: requestID)
    }
}

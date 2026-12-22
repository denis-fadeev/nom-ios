import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PhotoAttachment: Sendable {
    let captureKey: String
    let digest: String
    let thumbnail: Data

    static func identity(data: Data, filename: String, capturedAt: Date) throws -> (key: String, digest: String) {
        guard !data.isEmpty, data.count <= 50 * 1024 * 1024 else {
            throw MealImportError.invalid("Provide a photo of up to 50 MB. For ProRAW, use Convert Image → JPEG in your shortcut.")
        }
        guard capturedAt.timeIntervalSince1970.isFinite else {
            throw MealImportError.invalid("Couldn't read the photo date.")
        }
        let timestamp = capturedAt.timeIntervalSince1970.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(3)))
        let key = hash(Data("\(timestamp)|\(filename)".utf8))
        return (key, hash(data))
    }

    static func prepare(data: Data, filename: String, capturedAt: Date, maxPixelSize: Int = 1200) throws -> Self {
        let identity = try identity(data: data, filename: filename, capturedAt: capturedAt)
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else {
            throw MealImportError.invalid("Couldn't open the photo. Pass the image itself, rather than a filename or link.")
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw MealImportError.invalid("Couldn't save the photo.")
        }
        // Re-encode only the rendered pixels. EXIF/GPS and other source metadata are not copied.
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw MealImportError.invalid("Couldn't save the photo.")
        }
        return Self(captureKey: identity.key, digest: identity.digest, thumbnail: output as Data)
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct MealDraftPhoto: Identifiable, Sendable {
    let attachment: PhotoAttachment
    let takenAt: Date
    let preview: Data
    var id: String { attachment.digest }

    static func prepare(_ data: Data, takenAt: Date) async throws -> Self {
        try await Task.detached(priority: .userInitiated) {
            let photo = try PhotoAttachment.prepare(data: data, filename: "Meal.jpg", capturedAt: takenAt,
                                                    maxPixelSize: 2400)
            let preview = try PhotoAttachment.prepare(data: photo.thumbnail, filename: "Preview.jpg",
                                                      capturedAt: takenAt, maxPixelSize: 240)
            return Self(attachment: photo, takenAt: takenAt, preview: preview.thumbnail)
        }.value
    }
}

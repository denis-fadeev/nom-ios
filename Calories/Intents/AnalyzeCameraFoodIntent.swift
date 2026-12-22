import AppIntents
import Foundation
import UniformTypeIdentifiers

struct AnalyzeCameraFoodIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Analyze Camera Food"
    static let description = IntentDescription("Check the camera photo on device and send it for nutrition analysis only when Vision identifies food or a drink.")
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @Parameter(title: "Photo", supportedContentTypes: [.image]) var photo: IntentFile
    @Parameter(title: "Taken At", description: "The capture time of the original photo.") var takenAt: Date

    static var parameterSummary: some ParameterSummary {
        Summary("Analyze camera food in \(\.$photo) taken at \(\.$takenAt)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        UserDefaults.standard.set(true, forKey: ShortcutInstallation.hasSeenSetupKey)
        let data = photo.data
        let filename = photo.filename
        let capturedAt = takenAt
        let attachment = try await Task.detached { () -> PhotoAttachment? in
            let prepared = try PhotoAttachment.prepare(
                data: data, filename: filename, capturedAt: capturedAt, maxPixelSize: 2400
            )
            return try CameraFoodClassifier.containsFoodOrDrink(prepared.thumbnail) ? prepared : nil
        }.value
        guard let attachment else {
            return .result(value: "Skipped: Vision did not confidently identify food or a drink.")
        }
        return .result(value: try await AnalyzeMealPhotoIntent.submit(attachment, takenAt: capturedAt))
    }
}

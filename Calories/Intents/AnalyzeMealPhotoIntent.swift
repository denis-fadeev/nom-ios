import AppIntents
import Foundation
import UniformTypeIdentifiers

struct AnalyzeMealPhotoIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Analyze Meal Photo"
    static let description = IntentDescription("Send a food photo to Nom! for analysis using your connected ChatGPT plan.")
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @Parameter(title: "Photo", supportedContentTypes: [.image]) var photo: IntentFile
    @Parameter(title: "Taken At", description: "The capture time of the original photo.") var takenAt: Date

    static var parameterSummary: some ParameterSummary {
        Summary("Analyze meal photo \(\.$photo) taken at \(\.$takenAt)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let data = photo.data
        let filename = photo.filename
        let capturedAt = takenAt
        let attachment = try await Task.detached {
            try PhotoAttachment.prepare(data: data, filename: filename, capturedAt: capturedAt, maxPixelSize: 2400)
        }.value
        return .result(value: try await Self.submit(attachment, takenAt: takenAt))
    }

    @MainActor
    static func submit(_ attachment: PhotoAttachment, takenAt: Date) async throws -> String {
        let store = try AppServices.store()
        let queue = MealAnalysisQueue.shared
        let accepted = try queue.enqueue(photo: attachment, takenAt: takenAt, store: store, showsLiveActivity: true)
        await queue.process(store: store)
        return accepted ? "Photo received by Nom!" : "Nom! already received this photo."
    }
}

import AppIntents
import Foundation
import UniformTypeIdentifiers

struct AddMealIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Add Meal"
    static let description = IntentDescription("Save a food photo and its JSON v1 analysis to Nom! The app stays in the background.")
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    @Parameter(title: "Analysis JSON", description: "The entire Text response from Use ChatGPT.")
    var analysisJSON: String
    @Parameter(title: "Photo", description: "The same original photo that was analyzed.", supportedContentTypes: [.image])
    var photo: IntentFile
    @Parameter(title: "Taken At", description: "Date Taken from the original photo, not Current Date.")
    var takenAt: Date
    @Parameter(title: "Live Activity ID", description: "Result of Start Meal Analysis for this run.")
    var activityID: String?
    static var parameterSummary: some ParameterSummary {
        Summary("Add meal from \(\.$analysisJSON)") {
            \.$photo
            \.$takenAt
        }
    }
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        await MealActivityController.saving(activityID)
        do {
            let outcome = try await saveMeal()
            await MealActivityController.finish(activityID, outcome: outcome)
            return .result(value: outcome.message)
        } catch {
            await MealActivityController.fail(activityID, error: error)
            throw error
        }
    }

    private func saveMeal() async throws -> ImportOutcome {
        try Task.checkCancellation()
        let analysis = try MealAnalysis.decode(analysisJSON)
        let attachment = try PhotoAttachment.prepare(data: photo.data, filename: photo.filename, capturedAt: takenAt)
        return try await MainActor.run {
            try Task.checkCancellation()
            return try AppServices.store().insert(analysis: analysis, attachment: attachment, capturedAt: takenAt)
        }
    }
}

/// Optional early guard: avoids another model request after a duplicate camera-close trigger.
struct HasLoggedPhotoIntent: AppIntent {
    static let title: LocalizedStringResource = "Has Logged Photo"
    static let description = IntentDescription("Check whether this photo was already logged, including a meal that was later deleted.")
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    @Parameter(title: "Photo", supportedContentTypes: [.image]) var photo: IntentFile
    @Parameter(title: "Taken At") var takenAt: Date
    static var parameterSummary: some ParameterSummary {
        Summary("Has logged \(\.$photo) taken at \(\.$takenAt)")
    }
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let identity = try PhotoAttachment.identity(data: photo.data, filename: photo.filename, capturedAt: takenAt)
        let found = try await MainActor.run {
            try AppServices.store().hasImported(key: identity.key, digest: identity.digest)
        }
        return .result(value: found)
    }
}

import AppIntents
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Shortcuts analyzes the supplied input. Only a validated result becomes a saved meal.
struct ImportAnalyzedMealIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Save Analyzed Meal"
    static let description = IntentDescription("Save a meal analyzed from a photo or description. Runs in the background.")
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @Parameter(title: "Meal Input", supportedContentTypes: [.image, .plainText]) var mealInput: IntentFile
    @Parameter(title: "Analysis JSON") var analysisJSON: String
    @Parameter(title: "Meal Time") var mealTime: Date
    @Parameter(title: "Live Activity ID", description: "Result of Start Meal Analysis for this run.")
    var activityID: String?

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
        let data = mealInput.data
        guard !data.isEmpty, data.count <= 50 * 1024 * 1024,
              mealTime.timeIntervalSince1970.isFinite, mealTime <= Date.now.addingTimeInterval(300) else {
            throw MealImportError.invalid("Provide one photo or a description, and a valid meal time.")
        }
        let photo: Data?
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           CGImageSourceGetType(source) != nil, CGImageSourceGetCount(source) > 0 {
            photo = try PhotoAttachment.prepare(data: data, filename: mealInput.filename, capturedAt: mealTime).thumbnail
        } else {
            guard data.count <= 20_000, let text = String(data: data, encoding: .utf8),
                  text.count <= 4_000, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MealImportError.invalid("Provide one photo or a description of up to 4,000 characters.")
            }
            photo = nil
        }
        // Include the time captured before analysis: retries of this action are idempotent,
        // while deliberately logging the same food in a later run remains possible.
        var identity = Data("manual|\(mealTime.timeIntervalSince1970)|".utf8)
        identity.append(data)
        let key = "manual:" + SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
        return try await MainActor.run {
            try Task.checkCancellation()
            return try AppServices.store().insert(analysis: analysis, photo: photo, captureKey: key,
                                                   digest: key, capturedAt: mealTime)
        }
    }
}

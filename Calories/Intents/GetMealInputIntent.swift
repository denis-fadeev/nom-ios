import AppIntents
import Foundation
import UniformTypeIdentifiers

/// LiveActivityIntent keeps execution in the app that owns the temporary file.
struct GetMealInputIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Get Meal Input"
    static let description = IntentDescription("Get the photo or description just submitted in Nom!, without using the clipboard.")
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @Parameter(title: "Handoff Token") var handoffToken: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        guard handoffToken.hasPrefix(ManualAnalysis.handoffPrefix) else {
            throw MealImportError.invalid("Invalid meal input. Open Nom! and submit it again.")
        }
        let requestID = String(handoffToken.dropFirst(ManualAnalysis.handoffPrefix.count))
        let input = try ManualAnalysis.handoff.consume(requestID: requestID)
        return .result(value: IntentFile(data: input.data, filename: input.isPhoto ? "Meal.jpg" : "Meal.txt",
                                        type: input.isPhoto ? .jpeg : .plainText))
    }
}

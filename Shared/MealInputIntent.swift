import AppIntents
import Foundation
import Observation

enum MealInputMode: String, AppEnum {
    case camera, library, dictation, text

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Meal Input"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .camera: "Take Photo", .library: "Choose Photo",
        .dictation: "Dictate Meal", .text: "Describe Meal"
    ]
}

@MainActor @Observable
final class MealInputNavigation {
    static let shared = MealInputNavigation()
    struct Request: Identifiable {
        let id = UUID()
        let mode: MealInputMode
    }
    var pending: Request?
}

struct OpenMealInputIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Meal Input"
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "Meal Input") var target: MealInputMode

    init() {}
    init(_ mode: MealInputMode) { target = mode }

    @MainActor
    func perform() async throws -> some IntentResult {
        MealInputNavigation.shared.pending = .init(mode: target)
        return .result()
    }
}

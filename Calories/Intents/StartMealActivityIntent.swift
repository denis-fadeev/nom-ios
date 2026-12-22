import AppIntents

struct StartMealActivityIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Start Meal Analysis"
    static let description = IntentDescription("Show meal analysis progress. Run after food detection, or after choosing meal input manually.")
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: await MealActivityController.start())
    }
}

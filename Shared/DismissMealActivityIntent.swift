import ActivityKit
import AppIntents

/// Kept in both targets for cached cards from earlier builds and existing
/// shortcuts. New cards dismiss through their deep link or the system swipe.
struct DismissMealActivityIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Close Meal Activity"
    static let description = IntentDescription("Dismiss a finished meal card without deleting its diary entry.")
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @Parameter(title: "Activity ID") var activityID: String

    init() {}
    init(activityID: String) { self.activityID = activityID }

    func perform() async throws -> some IntentResult {
        if let activity = Activity<MealActivityAttributes>.activities.first(where: {
            $0.id == activityID && !$0.content.state.isRunning
        }) {
            await activity.end(activity.content, dismissalPolicy: .immediate)
        }
        return .result()
    }
}

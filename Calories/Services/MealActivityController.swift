import ActivityKit
import Foundation
import OSLog
import UIKit

/// Shortcuts starts a run and passes its ID into the save action. No meal input
/// or pending request is stored; the Live Activity holds only presentation state.
enum MealActivityController {
    private static let logger = Logger(subsystem: "org.example.mealdiary", category: "MealActivity")

    static func start() async -> String {
        await clearAbandonedActivities()
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return "" }
        let attributes = MealActivityAttributes(startedAt: .now)
        let state = MealActivityAttributes.ContentState(stage: .analyzing, title: "Analyzing meal",
                                                        detail: "Estimating calories and nutrients.", updatedAt: attributes.startedAt)
        do {
            let activity = try Activity.request(attributes: attributes,
                                                content: ActivityContent(state: state, staleDate: .now.addingTimeInterval(300),
                                                                         relevanceScore: attributes.relevanceScore),
                                                pushType: nil)
            return activity.id
        } catch {
            // Progress UI must never prevent meal analysis or saving.
            logger.error("Could not start Live Activity: \(String(describing: error), privacy: .public)")
            return ""
        }
    }

    static func saving(_ id: String?) async {
        guard let activity = activity(id) else { return }
        let state = MealActivityAttributes.ContentState(stage: .saving, title: "Adding meal",
                                                        detail: "Adding the result to your diary.", updatedAt: .now)
        await activity.update(ActivityContent(state: state, staleDate: .now.addingTimeInterval(60),
                                               relevanceScore: activity.attributes.relevanceScore))
    }

    static func finish(_ id: String?, outcome: ImportOutcome) async {
        guard let activity = activity(id) else { return }
        await complete(activity, state: outcome.activityState)
    }

    static func cancel(_ id: String?) async {
        guard let activity = activity(id) else { return }
        await activity.end(nil, dismissalPolicy: .immediate)
    }

    static func fail(_ id: String?, error: Error) async {
        guard let activity = activity(id) else { return }
        let state = MealActivityAttributes.ContentState(stage: .failed, title: "Meal not added",
                                                        detail: String(error.localizedDescription.prefix(300)), updatedAt: .now)
        await complete(activity, state: state)
    }

    private static func complete(_ activity: Activity<MealActivityAttributes>,
                                 state: MealActivityAttributes.ContentState) async {
        let content = ActivityContent(state: state, staleDate: nil,
                                      relevanceScore: activity.attributes.relevanceScore)
        await activity.update(content)
        let deadline = state.updatedAt.addingTimeInterval(MealActivityIslandCompletion.delay)
        await MealActivityIslandCompletion(activityID: activity.id, deadline: deadline).start()
    }

    fileprivate static func endFinishedActivity(_ id: String) async {
        // Resolve ActivityKit objects locally rather than passing its non-Sendable
        // Activity instances between the UIKit main actor and background executor.
        guard let activity = Activity<MealActivityAttributes>.activities.first(where: {
            $0.id == id && !$0.content.state.isRunning &&
                ($0.activityState == .active || $0.activityState == .stale)
        }) else { return }
        // Ending removes Dynamic Island, while .default retains the final
        // Lock Screen card until dismissal or ActivityKit's four-hour limit.
        await activity.end(activity.content, dismissalPolicy: .default)
    }

    static func dismissFinishedActivity(openedFrom url: URL) async {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "mealdiary-example",
              let id = components.queryItems?.first(where: { $0.name == "activityID" })?.value,
              let activity = Activity<MealActivityAttributes>.activities.first(where: {
                  $0.id == id && !$0.content.state.isRunning &&
                      $0.content.state.url.host == components.host &&
                      $0.content.state.url.path == components.path
              }) else { return }
        // Acknowledge just the tapped card, including errors and duplicates.
        // Other runs and the saved meal are untouched; swipe dismissal is system-owned.
        await activity.end(activity.content, dismissalPolicy: .immediate)
    }

    static func clearAbandonedActivities() async {
        // An external ChatGPT action may be terminated without invoking our save
        // action. The widget uses isStale meanwhile; clean up old runs on launch.
        for activity in Activity<MealActivityAttributes>.activities {
            // A retained Lock Screen result is already ended. Do not dismiss
            // it or reset its retention period on launch or the next meal.
            guard activity.activityState == .active || activity.activityState == .stale else { continue }
            if !activity.content.state.isRunning {
                // Recover a completed result if the process was terminated
                // during the island's grace period (also handles older builds).
                let deadline = activity.content.state.updatedAt.addingTimeInterval(MealActivityIslandCompletion.delay)
                if deadline > .now {
                    await MealActivityIslandCompletion(activityID: activity.id, deadline: deadline).start()
                } else {
                    await endFinishedActivity(activity.id)
                }
                continue
            }
            guard activity.content.state.updatedAt < .now.addingTimeInterval(-1_800) else { continue }
            let state = MealActivityAttributes.ContentState(stage: .unavailable, title: "Analysis status unavailable",
                                                            detail: "Check the run in Shortcuts.", updatedAt: .now)
            await activity.end(ActivityContent(state: state, staleDate: nil,
                                                relevanceScore: activity.attributes.relevanceScore), dismissalPolicy: .default)
        }
    }

    private static func activity(_ id: String?) -> Activity<MealActivityAttributes>? {
        guard let id, !id.isEmpty else { return nil }
        return Activity<MealActivityAttributes>.activities.first { $0.id == id && $0.content.state.isRunning }
    }
}

/// Keep the result in Dynamic Island briefly without making Shortcuts wait.
/// Ending after this delay keeps the Lock Screen result with the default policy.
/// If iOS withdraws background time, the island closes early; the card remains.
@MainActor
private final class MealActivityIslandCompletion {
    nonisolated static let delay: TimeInterval = 15
    private let activityID: String
    private let deadline: Date
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var task: Task<Void, Never>?

    init(activityID: String, deadline: Date) {
        self.activityID = activityID
        self.deadline = deadline
    }

    func start() async {
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Finish meal activity") { [weak self] in
            Task { @MainActor [weak self] in self?.task?.cancel() }
        }
        guard backgroundTask != .invalid else {
            await MealActivityController.endFinishedActivity(activityID)
            return
        }
        task = Task {
            defer {
                UIApplication.shared.endBackgroundTask(backgroundTask)
                backgroundTask = .invalid
                task = nil
            }
            // Cancellation means background time expired: end the island now,
            // preserving the final Lock Screen card with the default policy.
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            await MealActivityController.endFinishedActivity(activityID)
        }
    }
}

extension ImportOutcome {
    var activityState: MealActivityAttributes.ContentState {
        let summary: MealActivityAttributes.ContentState.NutritionSummary? = inserted ? .init(
            calories: "\(Int(calories.rounded())) kcal added",
            balance: "\(Int(remaining.rounded())) \(remaining >= 0 ? "left" : "over")".replacingOccurrences(of: "-", with: "−"),
            protein: NutritionInput.text(nutrition.protein), fat: NutritionInput.text(nutrition.fat),
            carbs: NutritionInput.text(nutrition.carbs), fiber: fiber.map(NutritionInput.text) ?? "—",
            needsReview: question != nil, isPastMeal: !capturedToday) : nil
        return .init(stage: inserted ? .added : .duplicate,
                     title: inserted ? (mealName ?? "Meal added") : "Already logged",
                     detail: String(activityDetail.prefix(600)), mealID: mealID, updatedAt: .now,
                     nutrition: summary)
    }

    var activityDetail: String {
        guard inserted else { return "This meal is already in your diary. No duplicate was added." }
        let macros = [
            "Protein \(NutritionInput.text(nutrition.protein)) g",
            "Fat \(NutritionInput.text(nutrition.fat)) g",
            "Carbs \(NutritionInput.text(nutrition.carbs)) g",
            "Fiber \(fiber.map(NutritionInput.text) ?? "—") g"
        ].joined(separator: " · ")
        let body = capturedToday ? macros : "Past meal · \(macros)"
        return question.map { body + "\n" + $0 } ?? body
    }
}

#if DEBUG
extension MealActivityController {
    /// Synthetic cards only: no diary writes, photos, or nutrition database reads.
    @MainActor
    static func showDemoActivities() async {
        for activity in Activity<MealActivityAttributes>.activities
            where activity.content.state.title.hasPrefix("Test · ") {
            await activity.end(activity.content, dismissalPolicy: .immediate)
        }
        let states: [MealActivityAttributes.ContentState] = [
            .init(stage: .added, title: "Test · Buckwheat bowl", detail: "", updatedAt: .now,
                  nutrition: .init(calories: "470 kcal added", balance: "175 left",
                                   protein: "25", fat: "18", carbs: "52", fiber: "7",
                                   needsReview: false, isPastMeal: false)),
            .init(stage: .analyzing, title: "Test · Analyzing meal",
                  detail: "Estimating calories and nutrients.", updatedAt: .now),
            .init(stage: .failed, title: "Test · Meal not added",
                  detail: "Test activity. Your diary has not changed.", updatedAt: .now)
        ]
        for state in states {
            do {
                let attributes = MealActivityAttributes(startedAt: .now)
                let activity = try Activity.request(attributes: attributes,
                    content: ActivityContent(state: state,
                                             staleDate: state.isRunning ? .now.addingTimeInterval(300) : nil,
                                             relevanceScore: attributes.relevanceScore), pushType: nil)
                if !state.isRunning { await complete(activity, state: state) }
                print("Started demo Live Activity: \(state.title)")
            } catch {
                print("Could not start demo Live Activity: \(error)")
            }
        }
    }
}
#endif

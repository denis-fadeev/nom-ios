import ActivityKit
import Foundation

struct MealActivityAttributes: ActivityAttributes, Sendable {
    let startedAt: Date

    // Keep this score through every update and the final end event. Equal
    // scores let iOS prefer the first run; a later start should stay above it.
    var relevanceScore: Double { startedAt.timeIntervalSinceReferenceDate }

    struct ContentState: Codable, Hashable, Sendable {
        enum Stage: String, Codable, Sendable {
            case analyzing, saving, added, duplicate, failed, unavailable
        }

        var stage: Stage
        var title: String
        var detail: String
        var mealID: UUID?
        var updatedAt: Date
        // Optional so activities started by the previous app version still decode.
        var nutrition: NutritionSummary?

        struct NutritionSummary: Codable, Hashable, Sendable {
            let calories: String
            let balance: String
            let protein: String
            let fat: String
            let carbs: String
            let fiber: String
            let needsReview: Bool
            let isPastMeal: Bool
        }

        var completedSteps: Int {
            switch stage {
            case .analyzing, .unavailable: 1
            case .saving, .failed: 2
            case .added, .duplicate: 3
            }
        }

        var activeStep: Int? {
            switch stage {
            case .analyzing: 2
            case .saving: 3
            default: nil
            }
        }

        var succeeded: Bool { stage == .added || stage == .duplicate }

        var isRunning: Bool { stage == .analyzing || stage == .saving }
        var url: URL {
            if let mealID { return URL(string: "mealdiary-example://meal/\(mealID.uuidString)")! }
            return URL(string: "mealdiary-example://today")!
        }

        func url(activityID: String) -> URL {
            // Only a tap on a finished card acknowledges its result. A tap
            // during analysis must not dismiss a run that finishes while opening.
            guard !isRunning else { return url }
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "activityID", value: activityID)]
            return components.url!
        }
    }
}

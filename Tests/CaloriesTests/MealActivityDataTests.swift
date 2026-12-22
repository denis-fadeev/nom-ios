import Foundation
import XCTest
@testable import Calories

@MainActor
final class MealActivityDataTests: XCTestCase {
    func testActivityStartedByPreviousBuildStillDecodes() throws {
        let oldState = Data(#"{"stage":"analyzing","title":"Analyzing meal","detail":"Estimating calories and nutrients.","updatedAt":1000}"#.utf8)
        let state = try JSONDecoder().decode(MealActivityAttributes.ContentState.self, from: oldState)
        XCTAssertNil(state.nutrition)
        XCTAssertNil(state.mealID)
        XCTAssertEqual(state.completedSteps, 1)
        XCTAssertEqual(state.activeStep, 2)
        XCTAssertTrue(state.isRunning)
    }

    func testSavedMealProducesNamedResultAndDuplicateDoesNotClaimAnotherImport() throws {
        let store = try MealStore.make(inMemory: true)
        let url = try XCTUnwrap(Bundle.main.url(forResource: "SampleMeal", withExtension: "json"))
        let analysis = try MealAnalysis.decode(String(contentsOf: url, encoding: .utf8))
        let date = Date.now
        let outcome = try store.insert(analysis: analysis, photo: nil, captureKey: "activity-test",
                                       digest: "activity-test", capturedAt: date, now: date)
        let state = outcome.activityState
        XCTAssertEqual(state.title, analysis.name)
        XCTAssertEqual(state.mealID, outcome.mealID)
        XCTAssertEqual(state.nutrition?.calories, "720 kcal added")
        XCTAssertEqual(state.nutrition?.balance, "1380 left")
        XCTAssertEqual(state.nutrition?.protein, "48")
        XCTAssertEqual(state.nutrition?.fiber, "6")
        XCTAssertEqual(state.completedSteps, 3)
        XCTAssertTrue(state.succeeded)

        let duplicate = try store.insert(analysis: analysis, photo: nil, captureKey: "activity-test",
                                         digest: "activity-test", capturedAt: date, now: date).activityState
        XCTAssertEqual(duplicate.stage, .duplicate)
        XCTAssertNil(duplicate.nutrition)
        XCTAssertNil(duplicate.mealID)
    }

    func testDetailedContentFitsActivityKitBudgetAndKeepsUnknownFiber() throws {
        let outcome = ImportOutcome(mealID: UUID(), mealName: String(repeating: "🍲", count: 100),
                                    inserted: true, nutrition: Nutrition(calories: 9999, protein: 999, fat: 999, carbs: 999),
                                    fiber: nil, remaining: -7899, capturedToday: false,
                                    question: String(repeating: "🍽", count: 180))
        let state = outcome.activityState
        XCTAssertEqual(state.nutrition?.fiber, "—")
        XCTAssertEqual(state.nutrition?.balance, "−7899 over")
        XCTAssertEqual(state.nutrition?.isPastMeal, true)
        XCTAssertEqual(state.nutrition?.needsReview, true)
        let encodedState = try JSONEncoder().encode(state)
        let attributes = MealActivityAttributes(startedAt: .now)
        XCTAssertLessThan(encodedState.count + (try JSONEncoder().encode(attributes)).count, 4096)
        XCTAssertEqual(try JSONDecoder().decode(MealActivityAttributes.ContentState.self, from: encodedState), state)
    }
}

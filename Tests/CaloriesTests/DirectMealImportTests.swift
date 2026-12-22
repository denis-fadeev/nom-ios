import AppIntents
import SwiftData
import UIKit
import XCTest
@testable import Calories

@MainActor
final class DirectMealImportTests: XCTestCase {
    override func tearDown() async throws { AppServices.testingStore = nil }

    private func intent(_ text: String = "Two eggs", time: Date = .now) throws -> ImportAnalyzedMealIntent {
        let intent = ImportAnalyzedMealIntent()
        intent.mealInput = IntentFile(data: Data(text.utf8), filename: "Meal.txt", type: .plainText)
        intent.mealTime = time
        intent.analysisJSON = try String(contentsOf: XCTUnwrap(Bundle.main.url(forResource: "SampleMeal", withExtension: "json")), encoding: .utf8)
        return intent
    }

    func testTextImportIsIdempotentEvenAfterDeletionButAllowsALaterMeal() async throws {
        let store = try MealStore.make(inMemory: true)
        AppServices.testingStore = store
        let firstTime = Date.now.addingTimeInterval(-60)
        let action = try intent(time: firstTime)
        _ = try await action.perform()
        _ = try await action.perform()
        let meals = try store.context.fetch(FetchDescriptor<Meal>())
        XCTAssertEqual(meals.count, 1)
        XCTAssertNil(meals.first?.photoData)
        XCTAssertEqual(meals.first?.capturedAt, firstTime)
        XCTAssertEqual(try store.totals(on: firstTime).calories, 720)
        try store.delete(XCTUnwrap(meals.first))
        _ = try await action.perform()
        XCTAssertEqual(try store.context.fetchCount(FetchDescriptor<Meal>()), 0)
        action.mealTime = firstTime.addingTimeInterval(30)
        _ = try await action.perform()
        XCTAssertEqual(try store.context.fetchCount(FetchDescriptor<Meal>()), 1)
    }

    func testPhotoImportKeepsImageAndMealTime() async throws {
        let store = try MealStore.make(inMemory: true)
        AppServices.testingStore = store
        let action = try intent()
        let data = UIGraphicsImageRenderer(size: CGSize(width: 50, height: 50)).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 50, height: 50))
        }
        action.mealInput = IntentFile(data: data, filename: "synthetic.jpg", type: .jpeg)
        _ = try await action.perform()
        let meal = try XCTUnwrap(store.context.fetch(FetchDescriptor<Meal>()).first)
        XCTAssertNotNil(UIImage(data: try XCTUnwrap(meal.photoData)))
        XCTAssertEqual(meal.capturedAt, action.mealTime)
    }

    func testInvalidInputOrAnalysisCannotWriteAMeal() async throws {
        let store = try MealStore.make(inMemory: true)
        AppServices.testingStore = store
        for input in ["", "  \n", String(repeating: "x", count: 4_001)] {
            let action = try intent(input)
            do { _ = try await action.perform(); XCTFail("Invalid input was saved") } catch { }
        }
        let action = try intent()
        action.analysisJSON = "not JSON"
        do { _ = try await action.perform(); XCTFail("Invalid response was saved") } catch { }
        let future = try intent(time: .now.addingTimeInterval(600))
        do { _ = try await future.perform(); XCTFail("Future meal was saved") } catch { }
        XCTAssertEqual(try store.context.fetchCount(FetchDescriptor<Meal>()), 0)
        XCTAssertEqual(try store.context.fetchCount(FetchDescriptor<ImportReceipt>()), 0)
    }

    func testLaunchUsesOnlyAnOpaqueTokenWithoutClipboardOrMealContent() throws {
        let requestID = UUID().uuidString
        for mode in [ManualAnalysis.InputMode.text, .photo] {
            let url = try XCTUnwrap(URLComponents(url: ManualAnalysis.launchURL(for: mode, requestID: requestID), resolvingAgainstBaseURL: false))
            let items = Dictionary(uniqueKeysWithValues: (url.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(url.scheme, "shortcuts")
            XCTAssertEqual(items["input"], "text")
            XCTAssertEqual(items["text"], "calories-handoff:" + requestID)
            XCTAssertEqual(items["x-success"], "mealdiary-example://manual/success?request=\(requestID)")
            XCTAssertEqual(items["x-error"], "mealdiary-example://manual/error?entry=\(mode.rawValue)&request=\(requestID)")
            XCTAssertEqual(items["x-cancel"], "mealdiary-example://manual/cancel?request=\(requestID)")
        }
    }
}

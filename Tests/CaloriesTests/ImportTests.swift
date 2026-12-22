import AppIntents
import ImageIO
import SwiftData
import UIKit
import XCTest
@testable import Calories

@MainActor
final class ImportTests: XCTestCase {
    private var sample: String {
        let url = Bundle.main.url(forResource: "SampleMeal", withExtension: "json")!
        return try! String(contentsOf: url, encoding: .utf8)
    }

    private func changed(_ mutate: (inout [String: Any]) -> Void) throws -> String {
        var root = try JSONSerialization.jsonObject(with: Data(sample.utf8)) as! [String: Any]
        mutate(&root)
        return String(data: try JSONSerialization.data(withJSONObject: root), encoding: .utf8)!
    }

    private func changedMeal(_ mutate: (inout [String: Any]) -> Void) throws -> String {
        try changed { root in
            var meal = root["meal"] as! [String: Any]
            mutate(&meal)
            root["meal"] = meal
        }
    }

    private func photo(color: UIColor = .systemGreen, size: CGFloat = 200) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).jpegData(withCompressionQuality: 0.85) { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        }
    }

    private func intent(json: String? = nil, data: Data? = nil, date: Date = .now, filename: String = "IMG_1234.JPG") -> AddMealIntent {
        let intent = AddMealIntent()
        intent.analysisJSON = json ?? sample
        intent.photo = IntentFile(data: data ?? photo(), filename: filename, type: .jpeg)
        intent.takenAt = date
        return intent
    }

    override func tearDown() async throws { AppServices.testingStore = nil }

    func testStrictSuccessfulContract() async throws {
        let analysis = try MealAnalysis.decode(sample)
        XCTAssertEqual(analysis.nutrition, Nutrition(calories: 720, protein: 48, fat: 24, carbs: 78))
        XCTAssertEqual(analysis.fiber_g, 6)
        XCTAssertNil(analysis.actionableClarification)
    }

    func testFiberSupportsLegacyResponsesAndZero() async throws {
        let legacy = try MealAnalysis.decode(changedMeal { $0.removeValue(forKey: "fiber_g") })
        XCTAssertNil(legacy.fiber_g, "Missing fiber in older responses must not become zero")
        XCTAssertEqual(try MealAnalysis.decode(changedMeal { $0["fiber_g"] = 0 }).fiber_g, 0)
        XCTAssertEqual(try MealAnalysis.decode(changedMeal { $0["fiber_g"] = 6.5 }).fiber_g, 6.5)
        let store = try MealStore.make(inMemory: true)
        AppServices.testingStore = store
        _ = try await intent(json: changedMeal { $0.removeValue(forKey: "fiber_g") }).perform()
        XCTAssertNil(try XCTUnwrap(store.context.fetch(FetchDescriptor<Meal>()).first).fiber)
    }

    func testDailyFiberSummaryKeepsMissingEstimatesVisible() {
        let empty = DailyFiberSummary([])
        XCTAssertEqual(empty.grams, 0)
        XCTAssertFalse(empty.isPartial)
        let legacy = DailyFiberSummary([nil, nil])
        XCTAssertNil(legacy.grams)
        XCTAssertEqual(legacy.knownMeals, 0)
        let partial = DailyFiberSummary([6, nil, 3.5])
        XCTAssertEqual(partial.grams, 9.5)
        XCTAssertEqual(partial.knownMeals, 2)
        XCTAssertEqual(partial.totalMeals, 3)
        XCTAssertTrue(partial.isPartial)
        let zero = DailyFiberSummary([0])
        XCTAssertEqual(zero.grams, 0)
        XCTAssertEqual(zero.knownMeals, 1)
        XCTAssertFalse(zero.isPartial)
        let complete = DailyFiberSummary([6, 8])
        XCTAssertEqual(complete.grams, 14)
        XCTAssertFalse(complete.isPartial)
    }

    func testDayHistoryGroupsCalendarDaysAndDisablesUnavailableDates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let first = ISO8601DateFormatter().date(from: "2026-03-08T06:30:00Z")!
        let second = ISO8601DateFormatter().date(from: "2026-03-08T07:30:00Z")!
        let zeroDay = calendar.date(byAdding: .day, value: -2, to: first)!
        let today = calendar.date(byAdding: .day, value: 1, to: first)!
        let future = calendar.date(byAdding: .day, value: 1, to: today)!
        let history = DayHistory([(first, 500), (second, 700), (zeroDay, 0), (future, 100)], calendar: calendar)
        XCTAssertEqual(history.caloriesByDay[DiaryDay.start(for: first, calendar: calendar)], 1200)
        XCTAssertTrue(history.canSelect(first, today: today, calendar: calendar))
        XCTAssertTrue(history.canSelect(zeroDay, today: today, calendar: calendar))
        XCTAssertTrue(history.canSelect(today, today: today, calendar: calendar))
        XCTAssertFalse(history.canSelect(calendar.date(byAdding: .day, value: -1, to: first)!, today: today, calendar: calendar))
        XCTAssertFalse(history.canSelect(future, today: today, calendar: calendar))
        XCTAssertEqual(DayHistory.dayID(first, calendar: calendar), "day-2026-03-07")
    }

    func testDayHistoryHasFinitePaddingAndKeepsAllRecordedDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let today = ISO8601DateFormatter().date(from: "2026-03-09T16:00:00Z")!
        let current = DiaryDay.start(for: today, calendar: calendar)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: current)! }
        let empty = DayHistory([]).days(today: today, calendar: calendar)
        XCTAssertEqual(empty.count, 11)
        XCTAssertEqual(empty.first, day(-5))
        XCTAssertEqual(empty.last, day(5))
        let history = DayHistory([(day(-60), 0), (day(-2), 500), (day(100), 100)], calendar: calendar)
        let days = history.days(today: today, calendar: calendar)
        XCTAssertEqual(days.count, 71)
        XCTAssertEqual(days.first, day(-65))
        XCTAssertEqual(days.last, day(5))
        XCTAssertTrue(days.contains(day(-60)))
        XCTAssertEqual(Set(days).count, days.count)
    }

    func testFiberTargetDefaultValidationAndPersistence() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("targets.store")
        try autoreleasepool {
            let store = try MealStore.make(url: url)
            let goals = try store.targets()
            XCTAssertEqual(goals.fiber, 28)
            try store.updateTargets(goals.nutrition, fiber: 35)
            for bad in [0.0, -1, 1501, .nan] {
                XCTAssertThrowsError(try store.updateTargets(Nutrition(calories: 1900), fiber: bad))
                XCTAssertEqual(try store.targets().calories, 2100)
                XCTAssertEqual(try store.targets().fiber, 35)
            }
            try store.updateTargets(goals.nutrition)
            XCTAssertEqual(try store.targets().fiber, 35)
        }
        let reopened = try MealStore.make(url: url)
        XCTAssertEqual(try reopened.targets().fiber, 35)
    }

    func testRejectsInvalidFiberInMealAndOptions() async throws {
        for value: Any in [-1, 1_501, "6", true, NSNull()] {
            XCTAssertThrowsError(try MealAnalysis.decode(changedMeal { $0["fiber_g"] = value }))
            let badOption = try changedMeal {
                $0["clarification"] = ["question": "Какой соус?", "options": [
                    ["label": "Томатный", "calories": 610, "protein_g": 40, "fat_g": 18, "carbs_g": 70, "fiber_g": value],
                    ["label": "Сливочный", "calories": 830, "protein_g": 40, "fat_g": 40, "carbs_g": 70, "fiber_g": 3]
                ]]
            }
            XCTAssertThrowsError(try MealAnalysis.decode(badOption))
        }
        XCTAssertThrowsError(try MealAnalysis.validateFiber(.nan))
        XCTAssertThrowsError(try MealAnalysis.validateFiber(.infinity))
    }

    func testFiberEditingAndClarification() async throws {
        let store = try MealStore.make(inMemory: true)
        AppServices.testingStore = store
        _ = try await intent(json: uncertainJSON()).perform()
        let meal = try XCTUnwrap(store.context.fetch(FetchDescriptor<Meal>()).first)
        XCTAssertEqual(meal.fiber, 6)
        try store.resolve(meal, option: nil)
        XCTAssertEqual(meal.fiber, 6, "Keeping an estimate keeps its fiber")
        let legacyOption = try XCTUnwrap(MealAnalysis.decode(uncertainJSON()).clarification?.options.last)
        try store.resolve(meal, option: legacyOption)
        XCTAssertNil(meal.fiber, "A replacement without fiber makes it unknown")
        try store.edit(meal, name: meal.name, nutrition: meal.nutrition, fiber: 8.5, capturedAt: meal.capturedAt)
        XCTAssertEqual(meal.fiber, 8.5)
        XCTAssertThrowsError(try store.edit(meal, name: "Invalid edit", nutrition: meal.nutrition, fiber: -1, capturedAt: meal.capturedAt))
        XCTAssertEqual(meal.fiber, 8.5)
        XCTAssertNotEqual(meal.name, "Invalid edit")
        let option = MealAnalysis.Option(label: "С овощами", calories: 700, protein_g: 30, fat_g: 20, carbs_g: 80, fiber_g: 10)
        try store.resolve(meal, option: option)
        XCTAssertEqual(meal.fiber, 10)
        try store.edit(meal, name: meal.name, nutrition: meal.nutrition, fiber: nil, capturedAt: meal.capturedAt)
        XCTAssertNil(meal.fiber)
    }

    func testRejectsProseCodeFencesAndTrailingContent() async {
        for text in ["```json\n\(sample)\n```", "Here is your result: \(sample)", sample + "Hello", "650–800 kcal", "[]"] {
            XCTAssertThrowsError(try MealAnalysis.decode(text))
        }
    }

    func testRejectsUnknownVersionAndBooleanVersion() async throws {
        for version: Any in [2, true, "1"] {
            XCTAssertThrowsError(try MealAnalysis.decode(changed { $0["schema_version"] = version }))
        }
    }

    func testRejectsMissingNullAndExtraKeys() async throws {
        XCTAssertThrowsError(try MealAnalysis.decode(changedMeal { $0.removeValue(forKey: "clarification") }))
        XCTAssertThrowsError(try MealAnalysis.decode(changedMeal { $0["kcal"] = 720 }))
        XCTAssertThrowsError(try MealAnalysis.decode(changed { $0.removeValue(forKey: "reason") }))
        XCTAssertThrowsError(try MealAnalysis.decode(changedMeal { $0["calorie_range"] = ["min": 610, "max": 840, "avg": 720] }))
    }

    func testRejectsInvalidNutritionAndRange() async throws {
        for value: Any in [-1, "720", true, 10_001] {
            XCTAssertThrowsError(try MealAnalysis.decode(changedMeal { $0["calories"] = value }))
        }
        XCTAssertThrowsError(try MealAnalysis.decode(changedMeal { $0["protein_g"] = -3 }))
        XCTAssertThrowsError(try MealAnalysis.decode(changedMeal { $0["calorie_range"] = ["min": 800, "max": 600] }))
        XCTAssertThrowsError(try MealAnalysis.decode(changedMeal { $0["confidence"] = 0.95 }))
        XCTAssertThrowsError(try Nutrition(calories: .nan).validated())
        XCTAssertThrowsError(try Nutrition(protein: .infinity).validated())
    }

    func testUnusableImageDoesNotBecomeInventedMeal() async throws {
        let json = "{\"schema_version\":1,\"status\":\"unusable_image\",\"meal\":null,\"reason\":\"Изображение отсутствует.\"}"
        XCTAssertThrowsError(try MealAnalysis.decode(json)) { error in
            XCTAssertEqual(error as? MealImportError, .unusableImage("Изображение отсутствует."))
        }
    }

    func testSuppressesLowImpactQuestionAndKeepsUsefulOne() async throws {
        let question: [String: Any] = ["question": "Какой был соус?", "options": [
            ["label": "Томатный", "calories": 610, "protein_g": 40, "fat_g": 18, "carbs_g": 70],
            ["label": "Сливочный", "calories": 830, "protein_g": 40, "fat_g": 40, "carbs_g": 70]
        ]]
        let ordinary = try MealAnalysis.decode(changedMeal { $0["clarification"] = question })
        XCTAssertNil(ordinary.actionableClarification)
        let uncertain = try MealAnalysis.decode(uncertainJSON())
        XCTAssertEqual(uncertain.actionableClarification?.options.count, 2)
        XCTAssertThrowsError(try MealAnalysis.decode(changedMeal { $0["clarification"] = ["question": "?", "options": []] }))
    }

    private func uncertainJSON() throws -> String {
        try changedMeal {
            $0["calorie_range"] = ["min": 500, "max": 1_000]
            $0["clarification"] = ["question": "Какой был соус?", "options": [
                ["label": "Томатный", "calories": 500, "protein_g": 40, "fat_g": 12, "carbs_g": 58],
                ["label": "Сливочный", "calories": 960, "protein_g": 40, "fat_g": 64, "carbs_g": 58]
            ]]
        }
    }

    func testIntentToSwiftDataToRemainingCalories() async throws {
        let store = try MealStore.make(inMemory: true)
        AppServices.testingStore = store
        let result = try await intent().perform()
        XCTAssertEqual(result.value, "≈720 kcal added · 1380 kcal left today")
        let meals = try store.context.fetch(FetchDescriptor<Meal>())
        XCTAssertEqual(meals.count, 1)
        XCTAssertEqual(meals.first?.name, "Chicken with rice")
        XCTAssertEqual(meals.first?.fiber, 6)
        XCTAssertNotNil(meals.first?.photoData)
        XCTAssertEqual(try store.totals(on: .now).calories, 720)
        XCTAssertEqual(try store.context.fetch(FetchDescriptor<ImportReceipt>()).count, 1)
    }

    func testInvalidResponseAndPhotoNeverChangeTotals() async throws {
        let store = try MealStore.make(inMemory: true)
        AppServices.testingStore = store
        do { _ = try await intent(json: "Not JSON").perform(); XCTFail("Must reject invalid JSON") } catch {}
        do { _ = try await intent(data: Data("not a photo".utf8)).perform(); XCTFail("Must reject invalid image") } catch {}
        XCTAssertEqual(try store.totals(on: .now).calories, 0)
        XCTAssertEqual(try store.context.fetch(FetchDescriptor<ImportReceipt>()).count, 0)
    }

    func testRepeatedAndConcurrentImportsAreIdempotent() async throws {
        let store = try MealStore.make(inMemory: true)
        AppServices.testingStore = store
        let action = intent()
        async let first = action.perform()
        async let second = action.perform()
        _ = try await (first, second)
        _ = try await intent(json: changedMeal { $0["calories"] = 800 }, filename: "renamed.jpg").perform()
        XCTAssertEqual(try store.context.fetch(FetchDescriptor<Meal>()).count, 1)
        XCTAssertEqual(try store.totals(on: .now).calories, 720)
    }

    func testPhotoMetadataIdentityCatchesDifferentEncoding() async throws {
        let store = try MealStore.make(inMemory: true)
        AppServices.testingStore = store
        let date = Date.now
        _ = try await intent(data: photo(color: .red), date: date).perform()
        _ = try await intent(data: photo(color: .blue), date: date).perform()
        XCTAssertEqual(try store.context.fetch(FetchDescriptor<Meal>()).count, 1)
    }

    func testEditsQuestionResolutionAndDeleteUpdateTotals() async throws {
        let store = try MealStore.make(inMemory: true)
        AppServices.testingStore = store
        let action = intent(json: try uncertainJSON())
        _ = try await action.perform()
        let meal = try XCTUnwrap(store.context.fetch(FetchDescriptor<Meal>()).first)
        let option = try XCTUnwrap(meal.clarification?.options.last)
        try store.resolve(meal, option: option)
        XCTAssertEqual(try store.totals(on: .now).calories, 960)
        XCTAssertNil(meal.clarification)
        try store.edit(meal, name: "Паста", nutrition: .init(calories: 650, protein: 30, fat: 20, carbs: 85), fiber: meal.fiber, capturedAt: meal.capturedAt)
        XCTAssertEqual(try store.totals(on: .now).calories, 650)
        try store.delete(meal)
        XCTAssertEqual(try store.totals(on: .now).calories, 0)
        _ = try await action.perform()
        XCTAssertEqual(try store.context.fetch(FetchDescriptor<Meal>()).count, 0, "Retry must not restore a deleted meal")
    }

    func testRecalculationReplacesNutritionInPlaceAndIgnoresRetries() throws {
        let store = try MealStore.make(inMemory: true)
        let photoData = photo()
        let capturedAt = Date.now.addingTimeInterval(-600)
        let outcome = try store.insert(analysis: MealAnalysis.decode(sample), photo: photoData,
                                       captureKey: "capture", digest: "digest", capturedAt: capturedAt,
                                       inputText: "Chicken and rice")
        let mealID = try XCTUnwrap(outcome.mealID)
        let requestID = UUID()
        let meal = try XCTUnwrap(store.mealAwaitingRecalculation(id: mealID, requestID: requestID))
        let revised = try MealAnalysis.decode(changedMeal {
            $0["calories"] = 360
            $0["protein_g"] = 24
            $0["fat_g"] = 12
            $0["carbs_g"] = 39
            $0["fiber_g"] = 3
            $0["calorie_range"] = ["min": 320, "max": 400]
        })

        try store.applyRecalculation(id: mealID, requestID: requestID, comment: "I ate half.",
                                     analysis: revised, sources: [])
        XCTAssertEqual(try store.context.fetch(FetchDescriptor<Meal>()).map(\.id), [mealID])
        XCTAssertEqual(try store.totals(on: capturedAt), revised.nutrition)
        XCTAssertEqual(meal.fiber, 3)
        XCTAssertEqual(meal.capturedAt, capturedAt)
        XCTAssertEqual(meal.photoData, photoData)
        XCTAssertEqual(meal.inputText, "Chicken and rice")
        XCTAssertEqual(meal.lastRecalculationComment, "I ate half.")

        try store.applyRecalculation(id: mealID, requestID: requestID, comment: "Retry",
                                     analysis: MealAnalysis.decode(sample), sources: [])
        XCTAssertEqual(try store.totals(on: capturedAt), revised.nutrition)
        XCTAssertEqual(meal.lastRecalculationComment, "I ate half.")

        try store.delete(meal)
        try store.applyRecalculation(id: mealID, requestID: UUID(), comment: "Late response",
                                     analysis: revised, sources: [])
        XCTAssertTrue(try store.context.fetch(FetchDescriptor<Meal>()).isEmpty)
    }

    func testUsesCaptureDayAndUpdatesTargets() async throws {
        let store = try MealStore.make(inMemory: true)
        AppServices.testingStore = store
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: .now)!
        let result = try await intent(date: yesterday).perform()
        XCTAssertEqual(try store.totals(on: .now).calories, 0)
        XCTAssertEqual(try store.totals(on: yesterday).calories, 720)
        XCTAssertTrue(result.value?.contains("Past meal") == true)
        try store.updateTargets(Nutrition(calories: 500, protein: 90, fat: 50, carbs: 150))
        let over = try await intent(data: photo(color: .purple)).perform()
        XCTAssertTrue(over.value?.contains("−220 kcal over") == true)
    }

    func testCalendarBoundaryAndDaylightSavingTime() async throws {
        let store = try MealStore.make(inMemory: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let date = ISO8601DateFormatter().date(from: "2026-03-08T06:30:00Z")!
        let afterDST = ISO8601DateFormatter().date(from: "2026-03-08T07:30:00Z")!
        let nextDay = ISO8601DateFormatter().date(from: "2026-03-09T04:00:00Z")!
        let analysis = try MealAnalysis.decode(sample)
        _ = try store.insert(analysis: analysis, attachment: PhotoAttachment.prepare(data: photo(), filename: "a.jpg", capturedAt: date), capturedAt: date, now: nextDay, calendar: calendar)
        _ = try store.insert(analysis: analysis, attachment: PhotoAttachment.prepare(data: photo(color: .red), filename: "b.jpg", capturedAt: afterDST), capturedAt: afterDST, now: nextDay, calendar: calendar)
        XCTAssertEqual(try store.totals(on: date, calendar: calendar).calories, 1_440)
        XCTAssertEqual(try store.totals(on: nextDay, calendar: calendar).calories, 0)
    }

    func testFourAMBoundaryKeepsPostMidnightMealsAndNotificationTotalsTogether() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tbilisi")!
        func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
        let dinner = date("2026-09-21T22:00:00+04:00")
        let midnight = date("2026-09-22T00:00:00+04:00")
        let snack = date("2026-09-22T01:00:00+04:00")
        let lastSecond = date("2026-09-22T03:59:59+04:00")
        let nextDay = date("2026-09-22T04:00:00+04:00")
        let expectedStart = date("2026-09-21T04:00:00+04:00")
        for instant in [dinner, midnight, snack, lastSecond] {
            XCTAssertEqual(DiaryDay.start(for: instant, calendar: calendar), expectedStart)
        }
        XCTAssertEqual(DiaryDay.start(for: nextDay, calendar: calendar), nextDay)
        XCTAssertEqual(DiaryDay.start(for: expectedStart, calendar: calendar), expectedStart)
        let store = try MealStore.make(inMemory: true)
        let analysis = try MealAnalysis.decode(sample)
        let evening = try store.insert(analysis: analysis, photo: nil, captureKey: "dinner", digest: "dinner",
                                      capturedAt: dinner, now: snack, calendar: calendar)
        XCTAssertTrue(evening.capturedToday)
        let night = try store.insert(analysis: analysis, photo: nil, captureKey: "snack", digest: "snack",
                                    capturedAt: snack, now: snack, calendar: calendar)
        XCTAssertTrue(night.capturedToday)
        XCTAssertEqual(night.remaining, 660)
        let duplicate = try store.insert(analysis: analysis, photo: nil, captureKey: "dinner", digest: "dinner",
                                        capturedAt: dinner, now: snack, calendar: calendar)
        XCTAssertFalse(duplicate.inserted)
        XCTAssertTrue(duplicate.capturedToday)
        XCTAssertEqual(duplicate.remaining, 660)
        _ = try store.insert(analysis: analysis, photo: nil, captureKey: "last", digest: "last",
                             capturedAt: lastSecond, now: lastSecond, calendar: calendar)
        let morning = try store.insert(analysis: analysis, photo: nil, captureKey: "morning", digest: "morning",
                                       capturedAt: nextDay, now: nextDay, calendar: calendar)
        XCTAssertEqual(morning.remaining, 1380)
        XCTAssertEqual(try store.totals(on: dinner, calendar: calendar).calories, 2160)
        XCTAssertEqual(try store.totals(on: nextDay, calendar: calendar).calories, 720)
        let history = DayHistory([(dinner, 720), (snack, 720), (lastSecond, 720), (nextDay, 720)], calendar: calendar)
        XCTAssertEqual(history.caloriesByDay[expectedStart], 2160)
        XCTAssertEqual(history.caloriesByDay[nextDay], 720)
        XCTAssertEqual(DayHistory.dayID(snack, calendar: calendar), "day-2026-09-21")
        XCTAssertFalse(history.canSelect(nextDay, today: snack, calendar: calendar))
        XCTAssertTrue(DayHistory([]).canSelect(expectedStart, today: snack, calendar: calendar))
    }

    func testFourAMIntervalsFollowLocalTimeAcrossDST() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        for (text, hours) in [("2026-03-07T16:00:00Z", 23.0), ("2026-10-31T16:00:00Z", 25.0)] {
            let date = ISO8601DateFormatter().date(from: text)!
            let interval = DiaryDay.interval(containing: date, calendar: calendar)
            XCTAssertEqual(interval.duration, hours * 3600)
            XCTAssertEqual(calendar.component(.hour, from: interval.start), 4)
            XCTAssertEqual(calendar.component(.hour, from: interval.end), 4)
            XCTAssertEqual(DiaryDay.start(for: interval.end.addingTimeInterval(-1), calendar: calendar), interval.start)
            XCTAssertEqual(DiaryDay.start(for: interval.end, calendar: calendar), interval.end)
        }
    }

    func testDiskPersistenceSurvivesReopeningContainer() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("test.store")
        let date = Date.now
        try autoreleasepool {
            let store = try MealStore.make(url: url)
            _ = try store.insert(analysis: MealAnalysis.decode(sample), attachment: PhotoAttachment.prepare(data: photo(), filename: "p.jpg", capturedAt: date), capturedAt: date)
        }
        let reopened = try MealStore.make(url: url)
        XCTAssertEqual(try reopened.totals(on: date).calories, 720)
        let meal = try XCTUnwrap(reopened.context.fetch(FetchDescriptor<Meal>()).first)
        XCTAssertEqual(meal.fiber, 6)
        XCTAssertNotNil(UIImage(data: try XCTUnwrap(meal.photoData)))
    }

    func testPhotoDownsamplingAndInvalidInputs() async throws {
        let attachment = try PhotoAttachment.prepare(data: photo(size: 1600), filename: "big.jpg", capturedAt: .now)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(attachment.thumbnail as CFData, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [CFString: Any]
        XCTAssertLessThanOrEqual(properties[kCGImagePropertyPixelWidth] as! Int, 1200)
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        XCTAssertThrowsError(try PhotoAttachment.identity(data: Data(), filename: "", capturedAt: .now))
        XCTAssertThrowsError(try PhotoAttachment.identity(data: photo(), filename: "", capturedAt: Date(timeIntervalSince1970: .nan)))
    }

    func testFailedSaveRollsBackMealAndDeduplicationReceipt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("readonly.store")
        try autoreleasepool { _ = try MealStore.make(url: url).targets() }
        let schema = MealStore.schema
        let config = ModelConfiguration("Calories", schema: schema, url: url, allowsSave: false, cloudKitDatabase: .none)
        let store = try MealStore(container: ModelContainer(for: schema, configurations: [config]))
        let date = Date.now
        let attachment = try PhotoAttachment.prepare(data: photo(), filename: "failure.jpg", capturedAt: date)
        XCTAssertThrowsError(try store.insert(analysis: MealAnalysis.decode(sample), attachment: attachment, capturedAt: date))
        XCTAssertEqual(try store.context.fetch(FetchDescriptor<Meal>()).count, 0)
        XCTAssertEqual(try store.context.fetch(FetchDescriptor<ImportReceipt>()).count, 0)
    }

    func testFutureTimestampIsRejectedWithoutSaving() async throws {
        let store = try MealStore.make(inMemory: true)
        AppServices.testingStore = store
        do { _ = try await intent(date: .now.addingTimeInterval(3600)).perform(); XCTFail("Future date") } catch {}
        XCTAssertEqual(try store.context.fetch(FetchDescriptor<Meal>()).count, 0)
    }

    func testEarlyDuplicateGuard() async throws {
        let store = try MealStore.make(inMemory: true)
        AppServices.testingStore = store
        let action = intent()
        let guardIntent = HasLoggedPhotoIntent()
        guardIntent.photo = action.photo
        guardIntent.takenAt = action.takenAt
        let before = try await guardIntent.perform()
        XCTAssertEqual(before.value, false)
        _ = try await action.perform()
        let after = try await guardIntent.perform()
        XCTAssertEqual(after.value, true)
    }
}

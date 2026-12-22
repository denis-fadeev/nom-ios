import SwiftData
import XCTest
@testable import Calories

@MainActor
final class DailyTargetHistoryTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func date(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }

    func testLegacyGoalsStayUnchangedAndEachDayUsesItsOwnRevision() throws {
        let store = try MealStore.make(inMemory: true)
        let firstChange = date("2026-10-04T16:00:00Z")
        let previousDay = date("2026-10-03T16:00:00Z")
        let nextChange = date("2026-10-06T16:00:00Z")
        let baseline = try store.targets(on: previousDay, calendar: calendar)
        baseline.calories = 1950
        baseline.fiber = 31
        try store.save()
        let original = baseline.nutrition
        let revised = Nutrition(calories: 2300, protein: 150, fat: 80, carbs: 250)
        try store.updateTargets(revised, fiber: 38, now: firstChange, calendar: calendar)
        try store.updateTargets(Nutrition(calories: 1800, protein: 110, fat: 60, carbs: 200),
                                fiber: 25, now: nextChange, calendar: calendar)

        XCTAssertEqual(try store.targets(on: previousDay, calendar: calendar).nutrition, original)
        XCTAssertEqual(try store.targets(on: previousDay, calendar: calendar).fiber, 31)
        XCTAssertEqual(try store.targets(on: firstChange, calendar: calendar).nutrition, revised)
        XCTAssertEqual(try store.targets(on: date("2026-10-05T16:00:00Z"), calendar: calendar).fiber, 38)
        XCTAssertEqual(try store.targets(on: nextChange, calendar: calendar).calories, 1800)
        XCTAssertEqual(try store.targets(on: date("2026-10-10T16:00:00Z"), calendar: calendar).fiber, 25)
        XCTAssertNil(baseline.effectiveFrom)
    }

    func testRepeatedChangesApplyToEntireDiaryDayAcrossMidnightAndDST() throws {
        let store = try MealStore.make(inMemory: true)
        // DST jumps from 01:59 to 03:00; both timestamps still belong to March 7.
        let beforeDST = date("2026-03-08T06:30:00Z")
        let afterDST = date("2026-03-08T07:30:00Z")
        try store.updateTargets(Nutrition(calories: 1900), fiber: 32, now: beforeDST, calendar: calendar)
        try store.updateTargets(Nutrition(calories: 1800), now: afterDST, calendar: calendar)
        XCTAssertEqual(try store.context.fetch(FetchDescriptor<DailyTargets>()).count, 2)
        XCTAssertEqual(try store.targets(on: date("2026-03-07T09:00:00Z"), calendar: calendar).calories, 1800)
        XCTAssertEqual(try store.targets(on: date("2026-03-07T08:59:59Z"), calendar: calendar).calories, 2100)
        XCTAssertEqual(try store.targets(on: beforeDST, calendar: calendar).fiber, 32)

        let fourAM = date("2026-03-08T08:00:00Z")
        try store.updateTargets(Nutrition(calories: 2200), fiber: 40, now: fourAM, calendar: calendar)
        XCTAssertEqual(try store.targets(on: date("2026-03-08T07:59:59Z"), calendar: calendar).calories, 1800)
        XCTAssertEqual(try store.targets(on: fourAM, calendar: calendar).calories, 2200)
        XCTAssertEqual(try store.context.fetch(FetchDescriptor<DailyTargets>()).count, 3)
        XCTAssertThrowsError(try store.updateTargets(Nutrition(calories: 0), fiber: 20, now: fourAM, calendar: calendar))
        XCTAssertEqual(try store.targets(on: fourAM, calendar: calendar).fiber, 40)
    }

    func testHistorySurvivesReopeningAndSavingUnchangedGoalsAddsNoRevision() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.store")
        let change = date("2026-10-04T16:00:00Z")
        try autoreleasepool {
            let store = try MealStore.make(url: url)
            let original = try store.targets(on: change, calendar: calendar)
            try store.updateTargets(original.nutrition, fiber: original.fiber, now: change, calendar: calendar)
            XCTAssertEqual(try store.context.fetch(FetchDescriptor<DailyTargets>()).count, 1)
            try store.updateTargets(Nutrition(calories: 2400), fiber: 36, now: change, calendar: calendar)
        }
        let reopened = try MealStore.make(url: url)
        XCTAssertEqual(try reopened.targets(on: date("2026-10-03T16:00:00Z"), calendar: calendar).calories, 2100)
        XCTAssertEqual(try reopened.targets(on: change, calendar: calendar).calories, 2400)
        XCTAssertEqual(try reopened.targets(on: change, calendar: calendar).fiber, 36)
    }

    func testExistingStoreMigratesWithoutChangingLegacyGoals() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("legacy.store")
        try autoreleasepool {
            let schema = Schema(versionedSchema: LegacyTargetsSchema.self)
            let configuration = ModelConfiguration("Calories", schema: schema, url: url, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            let legacy = LegacyTargetsSchema.DailyTargets()
            legacy.calories = 1750
            legacy.fiber = 33
            container.mainContext.insert(legacy)
            try container.mainContext.save()
        }
        let migrated = try MealStore.make(url: url)
        let change = date("2026-10-04T16:00:00Z")
        XCTAssertEqual(try migrated.targets(on: change, calendar: calendar).calories, 1750)
        XCTAssertNil(try migrated.targets(on: change, calendar: calendar).effectiveFrom)
        try migrated.updateTargets(Nutrition(calories: 2250), fiber: 40, now: change, calendar: calendar)
        XCTAssertEqual(try migrated.targets(on: date("2026-10-03T16:00:00Z"), calendar: calendar).calories, 1750)
        XCTAssertEqual(try migrated.targets(on: date("2026-10-03T16:00:00Z"), calendar: calendar).fiber, 33)
    }
}

/// The pre-history model shape, used only to create a synthetic store for migration.
private enum LegacyTargetsSchema: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [Meal.self, ImportReceipt.self, DailyTargets.self] }

    @Model
    final class DailyTargets {
        var key: String = "daily-targets"
        var calories: Double = 2100
        var protein: Double = 120
        var fat: Double = 70
        var carbs: Double = 248
        var fiber: Double = 28

        init() {}
    }
}

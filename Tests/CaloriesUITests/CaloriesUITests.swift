import XCTest

final class CaloriesUITests: XCTestCase {
    @MainActor
    func testMealDeletionRequiresConfirmationAndUpdatesTotals() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-history-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remaining = app.staticTexts["remainingCalories"]
        XCTAssertTrue(remaining.waitForExistence(timeout: 10))
        XCTAssertEqual((remaining.value as? String)?.filter(\.isNumber), "1380")
        app.staticTexts["Chicken with rice"].tap()
        let deleteMeal = app.buttons["deleteMeal"]
        for _ in 0..<5 {
            if deleteMeal.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(deleteMeal.isHittable)
        deleteMeal.tap()
        // iOS 27 exposes the confirmation button through nested accessibility wrappers.
        let confirm = app.buttons.matching(identifier: "confirmDeleteMeal").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Chicken with rice"].exists, "Requesting deletion must keep the meal open until confirmation")
        confirm.tap()
        XCTAssertTrue(remaining.waitForExistence(timeout: 5))
        XCTAssertEqual((remaining.value as? String)?.filter(\.isNumber), "2100")
        XCTAssertFalse(app.staticTexts["Chicken with rice"].exists)
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.45))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.45))
        left.press(forDuration: 0.05, thenDragTo: right)
        XCTAssertTrue(app.staticTexts["Salmon bowl"].waitForExistence(timeout: 5))
        right.press(forDuration: 0.05, thenDragTo: left)
        XCTAssertTrue(app.staticTexts["No meals yet"].waitForExistence(timeout: 5), "Today remains reachable even without meals")
        XCTAssertEqual((remaining.value as? String)?.filter(\.isNumber), "2100")
    }

    @MainActor
    func testHistorySelectionBoundariesAndFiberTarget() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-history-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.staticTexts["remainingCalories"].waitForExistence(timeout: 10))
        for identifier in ["describeMeal", "chooseMealPhoto"] {
            let action = app.toolbars.buttons[identifier]
            XCTAssertTrue(action.waitForExistence(timeout: 5), "Meal input belongs to the system toolbar")
            XCTAssertTrue(action.isHittable)
        }
        func day(_ offset: Int) -> XCUIElement {
            let calendar = Calendar.current
            let anchor = calendar.component(.hour, from: .now) < 4
                ? calendar.date(byAdding: .day, value: -1, to: .now)! : .now
            let date = calendar.date(byAdding: .day, value: offset, to: anchor)!
            let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
            return app.buttons[String(format: "day-%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)]
        }
        XCTAssertTrue(day(-1).waitForExistence(timeout: 5))
        let strip = app.scrollViews["dayHistory"]
        XCTAssertEqual(day(0).frame.midX, strip.frame.midX, accuracy: 2)
        XCTAssertFalse(day(6).exists)
        XCTAssertFalse(day(-16).exists)
        XCTAssertFalse(day(1).isEnabled)
        XCTAssertFalse(day(-2).isEnabled)
        day(-1).tap()
        XCTAssertTrue(app.staticTexts["Salmon bowl"].waitForExistence(timeout: 5))
        XCTAssertEqual((app.staticTexts["remainingCalories"].value as? String)?.filter(\.isNumber), "1200")
        XCTAssertEqual(app.staticTexts["dailyFiber"].label, "9 / 28 g")
        day(-3).tap()
        XCTAssertTrue(app.staticTexts["Water"].waitForExistence(timeout: 5))
        XCTAssertEqual((app.staticTexts["remainingCalories"].value as? String)?.filter(\.isNumber), "2100")
        // The safe-area bar's accessibility frame includes the navigation bar.
        // Drag through an actual day cell, not the center of that larger frame.
        let dragY = day(-3).frame.midY - strip.frame.minY
        let dragStart = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0))
            .withOffset(CGVector(dx: 0, dy: dragY))
        let dragEnd = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0))
            .withOffset(CGVector(dx: 0, dy: dragY))
        for _ in 0..<8 {
            if day(-10).exists && strip.frame.contains(day(-10).frame) { break }
            dragStart.press(forDuration: 0.1, thenDragTo: dragEnd, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(day(-10).exists && strip.frame.contains(day(-10).frame),
                      "The earliest recorded day stays accessible: strip \(strip.frame), day \(day(-10).frame)")
        day(-10).tap()
        XCTAssertTrue(app.staticTexts["Earlier meal"].waitForExistence(timeout: 5))
        app.buttons["returnToToday"].tap()
        XCTAssertTrue(app.staticTexts["Chicken with rice"].waitForExistence(timeout: 5))
        app.buttons["settings"].tap()
        let field = app.textFields["fiberTargetField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "28")
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + "35")
        app.buttons["saveTargets"].tap()
        XCTAssertTrue(app.staticTexts["dailyFiber"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["dailyFiber"].label, "6 / 35 g")
    }

    @MainActor
    func testFirstLaunchSetupAppearsOnceAndEmptyHistoryIsBounded() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let arguments = ["-ui-testing", "-empty-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchArguments = arguments + ["-reset-setup"]
        app.launch()
        XCTAssertTrue(app.buttons["connectChatGPT"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["dismissShortcutSetup"].exists)
        app.buttons["connectChatGPT"].tap()
        XCTAssertTrue(app.buttons["installShortcut"].waitForExistence(timeout: 5))
        app.buttons["dismissShortcutSetup"].tap()
        XCTAssertTrue(app.staticTexts["remainingCalories"].waitForExistence(timeout: 5))
        let strip = app.scrollViews["dayHistory"]
        func day(_ offset: Int) -> XCUIElement {
            let calendar = Calendar.current
            let anchor = calendar.component(.hour, from: .now) < 4
                ? calendar.date(byAdding: .day, value: -1, to: .now)! : .now
            let date = calendar.date(byAdding: .day, value: offset, to: anchor)!
            let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
            return app.buttons[String(format: "day-%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)]
        }
        XCTAssertTrue(day(0).isEnabled)
        XCTAssertEqual(day(0).frame.midX, strip.frame.midX, accuracy: 2)
        XCTAssertFalse(day(-1).isEnabled)
        XCTAssertFalse(day(1).isEnabled)
        strip.swipeLeft()
        XCTAssertFalse(day(6).exists)
        strip.swipeRight()
        XCTAssertFalse(day(-6).exists)
        app.terminate()
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.staticTexts["remainingCalories"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["dismissShortcutSetup"].exists)
        app.buttons["settings"].tap()
        XCTAssertTrue(app.buttons["setupAutomation"].waitForExistence(timeout: 5))
        app.buttons["setupAutomation"].tap()
        XCTAssertTrue(app.buttons["installShortcut"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testImportedMealCanBeEditedAndRemainingUpdates() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remaining = app.staticTexts["remainingCalories"]
        XCTAssertTrue(remaining.waitForExistence(timeout: 10))
        XCTAssertEqual((remaining.value as? String)?.filter(\.isNumber), "1380")
        XCTAssertEqual(app.staticTexts["dailyFiber"].label, "6 / 28 g")
        app.staticTexts["Chicken with rice"].tap()
        let editMeal = app.buttons["editMeal"]
        for _ in 0..<5 {
            if editMeal.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(editMeal.isHittable)
        editMeal.tap()
        let field = app.textFields["caloriesField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        // Right-aligned field: tap after the last digit, not the empty leading half.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        let existing = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        field.typeText("800")
        XCTAssertEqual(field.value as? String, "800")
        let fiberField = app.textFields["fiberField"]
        fiberField.tap()
        fiberField.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        let previousFiber = fiberField.value as? String ?? ""
        fiberField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previousFiber.count))
        fiberField.typeText("8")
        app.buttons["saveMeal"].tap()
        XCTAssertTrue(app.staticTexts["800 kcal"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.descendants(matching: .any)["mealFiber"].value as? String, "8 grams")
        app.navigationBars["Chicken with rice"].buttons["BackButton"].tap()
        XCTAssertTrue(remaining.waitForExistence(timeout: 5))
        XCTAssertEqual((remaining.value as? String)?.filter(\.isNumber), "1300")
        XCTAssertEqual(app.staticTexts["dailyFiber"].label, "8 / 28 g")
    }

    @MainActor
    func testContentSwipesSkipEmptyDaysAndHoldReturnsToToday() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-history-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remaining = app.staticTexts["remainingCalories"]
        XCTAssertTrue(remaining.waitForExistence(timeout: 10))
        func swipe(forward: Bool) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: forward ? 0.8 : 0.2, dy: 0.45))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: forward ? 0.2 : 0.8, dy: 0.45))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        swipe(forward: false)
        XCTAssertTrue(app.staticTexts["Salmon bowl"].waitForExistence(timeout: 5))
        swipe(forward: false)
        XCTAssertTrue(app.staticTexts["Water"].waitForExistence(timeout: 5))
        swipe(forward: false)
        XCTAssertTrue(app.staticTexts["Earlier meal"].waitForExistence(timeout: 5))
        swipe(forward: false)
        XCTAssertTrue(app.staticTexts["Earlier meal"].exists)
        swipe(forward: true)
        XCTAssertTrue(app.staticTexts["Water"].waitForExistence(timeout: 5))
        app.scrollViews["dayHistory"].press(forDuration: 0.7)
        XCTAssertTrue(app.staticTexts["Chicken with rice"].waitForExistence(timeout: 5))
        swipe(forward: true)
        XCTAssertTrue(app.staticTexts["Chicken with rice"].exists)
    }

    @MainActor
    func testSwipingMealRowsChangesDaysWithoutOpeningDetails() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-history-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let chicken = app.staticTexts["Chicken with rice"]
        XCTAssertTrue(chicken.waitForExistence(timeout: 10))
        func swipeRow(_ title: XCUIElement, forward: Bool) {
            // Use a consistent distance even when the title itself is very short.
            let left = title.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            let right = left.withOffset(CGVector(dx: 160, dy: 0))
            (forward ? right : left).press(forDuration: 0.05, thenDragTo: forward ? left : right)
            XCTAssertFalse(app.buttons["editMeal"].exists)
        }
        swipeRow(chicken, forward: false)
        let salmon = app.staticTexts["Salmon bowl"]
        XCTAssertTrue(salmon.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["editMeal"].exists)
        swipeRow(salmon, forward: false)
        let water = app.staticTexts["Water"]
        XCTAssertTrue(water.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["editMeal"].exists)
        swipeRow(water, forward: true)
        XCTAssertTrue(salmon.waitForExistence(timeout: 5))
        salmon.tap()
        XCTAssertTrue(app.buttons["editMeal"].waitForExistence(timeout: 5), "A normal row tap still opens details")
    }
}

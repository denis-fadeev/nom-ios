import AppIntents
import UIKit
import XCTest
@testable import Calories

@MainActor
final class MealInputHandoffTests: XCTestCase {
    func testTransferSurvivesRecreationAndCanOnlyBeReadOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = Data("Two eggs 🍳".utf8)
        let id = try MealInputHandoff(directory: directory).save(data: data, isPhoto: false)
        let reopened = MealInputHandoff(directory: directory)
        let input = try reopened.consume(requestID: id)
        XCTAssertEqual(input.data, data)
        XCTAssertFalse(input.isPhoto)
        XCTAssertThrowsError(try reopened.consume(requestID: id))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testExpirationAndCleanupPreserveOtherActiveRequests() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let transfer = MealInputHandoff(directory: directory)
        let now = Date.now
        let old = try transfer.save(data: Data("Old input".utf8), isPhoto: false, now: now)
        let active = try transfer.save(data: Data([1, 2, 3]), isPhoto: true, now: now.addingTimeInterval(240))
        transfer.purgeExpired(now: now.addingTimeInterval(301))
        XCTAssertThrowsError(try transfer.consume(requestID: old, now: now.addingTimeInterval(301)))
        let input = try transfer.consume(requestID: active, now: now.addingTimeInterval(301))
        XCTAssertTrue(input.isPhoto)
        XCTAssertEqual(input.data, Data([1, 2, 3]))
    }

    func testExpiredInputIsRejectedWithoutPriorCleanupAndInvalidIDsCannotReadFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let transfer = MealInputHandoff(directory: directory)
        let now = Date.now
        let id = try transfer.save(data: Data("Two eggs".utf8), isPhoto: false, now: now)
        XCTAssertThrowsError(try transfer.consume(requestID: id, now: now.addingTimeInterval(300)))
        XCTAssertThrowsError(try transfer.consume(requestID: "../outside"))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testCallbacksOnlyRemoveTheirOwnRequest() throws {
        let first = try ManualAnalysis.prepareHandoff(text: "Two eggs")
        let second = try ManualAnalysis.prepareHandoff(text: "One apple")
        defer { ManualAnalysis.clearHandoff(requestID: second) }
        ManualAnalysis.clearHandoff(requestID: first)
        XCTAssertThrowsError(try ManualAnalysis.handoff.consume(requestID: first))
        XCTAssertEqual(try ManualAnalysis.handoff.consume(requestID: second).data, Data("One apple".utf8))
    }

    func testAppActionReturnsTypedTextAndPhotoWithoutChangingClipboard() async throws {
        let changeCount = UIPasteboard.general.changeCount
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).jpegData(withCompressionQuality: 0.8) {
            UIColor.green.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        for (data, isPhoto) in [(Data("Two eggs".utf8), false), (photo, true)] {
            let id = isPhoto ? try ManualAnalysis.prepareHandoff(photo: data)
                             : try ManualAnalysis.prepareHandoff(text: "Two eggs")
            defer { ManualAnalysis.clearHandoff(requestID: id) }
            let action = GetMealInputIntent()
            action.handoffToken = ManualAnalysis.handoffPrefix + id
            let result = try await action.perform()
            let file = try XCTUnwrap(result.value)
            XCTAssertEqual(file.data, data)
            XCTAssertEqual(file.type, isPhoto ? .jpeg : .plainText)
            XCTAssertEqual(file.filename, isPhoto ? "Meal.jpg" : "Meal.txt")
            do { _ = try await action.perform(); XCTFail("Consumed input was reused") } catch { }
        }
        XCTAssertEqual(UIPasteboard.general.changeCount, changeCount)
        let invalid = GetMealInputIntent()
        invalid.handoffToken = "../outside"
        do { _ = try await invalid.perform(); XCTFail("Invalid token was accepted") } catch { }
    }
}

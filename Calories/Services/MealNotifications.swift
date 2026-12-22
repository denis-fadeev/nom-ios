import Foundation
import Observation
import UserNotifications

@MainActor @Observable
final class AppNavigation {
    static let shared = AppNavigation()
    var mealID: UUID?

    func handle(_ response: UNNotificationResponse) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let text = response.notification.request.content.userInfo["mealID"] as? String,
              let id = UUID(uuidString: text) else { return }
        mealID = id
    }
}

// Retains tap handling for notifications delivered by older versions.
// Meal imports now finish their Live Activity and never post a notification.
final class MealNotifications: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = MealNotifications()
    func install() { UNUserNotificationCenter.current().delegate = self }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async { completionHandler([.banner, .list]) }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let id = response.actionIdentifier == UNNotificationDefaultActionIdentifier
            ? (response.notification.request.content.userInfo["mealID"] as? String).flatMap(UUID.init(uuidString:))
            : nil
        // UIKit updates scene restoration when this completion runs. The async delegate
        // bridge can invoke it on a cooperative executor, which crashes on notification taps.
        // Keep both navigation and the system completion on the main queue, including
        // dismissals and notifications whose meal identifier is missing or invalid.
        DispatchQueue.main.async {
            if let id { AppNavigation.shared.mealID = id }
            completionHandler()
        }
    }
}

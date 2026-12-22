import SwiftUI
import SwiftData
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        MealNotifications.shared.install()
        Task { await MealActivityController.clearAbandonedActivities() }
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        if session.role == .windowApplication { configuration.delegateClass = NotificationSceneDelegate.self }
        return configuration
    }
}

final class NotificationSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        // A tap that creates the first window is delivered with the scene connection.
        if let response = options.notificationResponse { AppNavigation.shared.handle(response) }
    }
}

@main
struct CaloriesApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var interfaceLocale = AppFormat.interfaceLocale
    private let store: Result<MealStore, Error>
    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-testing") {
            if ProcessInfo.processInfo.arguments.contains("-reset-setup") {
                UserDefaults.standard.removeObject(forKey: "uiTest.completedSetup")
            }
            do { AppServices.testingStore = try UITestFixture.makeStore() }
            catch { store = .failure(error); return }
        }
        #endif
        store = Result { try AppServices.store() }
    }
    @ViewBuilder private func root(_ store: MealStore) -> some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-testing") {
            UITestDiaryRoot(store: store)
        } else {
            DiaryRoot(store: store)
        }
        #else
        DiaryRoot(store: store)
        #endif
    }

    var body: some Scene {
        WindowGroup {
            switch store {
            case .success(let store):
                root(store).modelContainer(store.container).tint(.primary)
                    .environment(\.locale, interfaceLocale)
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .active { interfaceLocale = AppFormat.interfaceLocale }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
                        interfaceLocale = AppFormat.interfaceLocale
                    }
                    .task {
                        #if DEBUG
                        if ProcessInfo.processInfo.arguments.contains("-demo-live-activities") {
                            await MealActivityController.showDemoActivities()
                        }
                        #endif
                    }
            case .failure(let error):
                ContentUnavailableView {
                    Label("Couldn't open your diary", systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text("Your data has not been deleted. Close and reopen the app.\n\(error.localizedDescription)")
                }
            }
        }
    }
}

private struct DiaryRoot: View {
    let store: MealStore
    private enum Screen { case signIn, camera, diary }
    @State private var screen: Screen?
    @AppStorage("diary.hasConnectedChatGPT") private var hasConnected = false
    private let account = ChatGPTAccount.shared

    var body: some View {
        Group {
            switch screen {
            case nil: Color.clear
            case .signIn:
                SetupView(startAtSignIn: true)
            case .camera:
                SetupView { screen = .diary }
            case .diary:
                TodayView(store: store)
            }
        }
        .onChange(of: account.isConnected, initial: true) { _, connected in
            route(connected: connected)
        }
    }

    private func route(connected: Bool) {
        let defaults = UserDefaults.standard
        if connected {
            hasConnected = true
            let previouslyShown = (1...3).contains { defaults.bool(forKey: "hasSeenCameraOnboardingV\($0)") }
            let cameraOffered = previouslyShown || defaults.bool(forKey: "completedCameraOnboardingV4")
                || defaults.bool(forKey: ShortcutInstallation.hasSeenSetupKey)
            screen = cameraOffered ? .diary : .camera
            return
        }

        // A returning user must be able to read the diary even if credentials expired.
        if !hasConnected {
            let mealCount = try? store.context.fetchCount(FetchDescriptor<Meal>())
            hasConnected = defaults.bool(forKey: "chatgpt.hasExplainedPlan")
                || defaults.bool(forKey: "completedCameraOnboardingV4")
                || (mealCount ?? 0) > 0
        }
        screen = hasConnected ? .diary : .signIn
        if !hasConnected { account.recheckConnection() }
    }
}

#if DEBUG
private struct UITestDiaryRoot: View {
    let store: MealStore
    @AppStorage("uiTest.completedSetup") private var finished = false
    var body: some View {
        if ProcessInfo.processInfo.arguments.contains("-empty-fixture") && !finished {
            SetupView(startAtSignIn: true) { finished = true }
        } else {
            TodayView(store: store)
        }
    }
}

@MainActor
enum UITestFixture {
    static func makeStore() throws -> MealStore {
        let store = try MealStore.make(inMemory: true)
        if ProcessInfo.processInfo.arguments.contains("-empty-fixture") { return store }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 240)).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.label.withAlphaComponent(0.18).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 240, height: 240))
            UIColor.white.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 35, y: 35, width: 170, height: 170))
        }
        let url = Bundle.main.url(forResource: "SampleMeal", withExtension: "json")!
        let analysis = try MealAnalysis.decode(String(contentsOf: url, encoding: .utf8))
        let attachment = try PhotoAttachment.prepare(data: image, filename: "ui-test.jpg", capturedAt: .now)
        _ = try store.insert(analysis: analysis, attachment: attachment, capturedAt: .now)
        if ProcessInfo.processInfo.arguments.contains("-history-fixture") {
            for (offset, name, calories, fiber) in [(-1, "Salmon bowl", 900.0, 9.0), (-3, "Water", 0.0, 0.0), (-10, "Earlier meal", 540.0, 5.0)] {
                let date = Calendar.autoupdatingCurrent.date(byAdding: .day, value: offset, to: .now)!
                let image = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 240)).jpegData(withCompressionQuality: 0.8) { context in
                    UIColor(hue: CGFloat(-offset) / 12, saturation: 0.2, brightness: 0.95, alpha: 1).setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 240, height: 240))
                }
                var object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
                var values = object["meal"] as! [String: Any]
                values["name"] = name
                values["calories"] = calories
                values["fiber_g"] = fiber
                values["calorie_range"] = ["min": calories, "max": calories]
                object["meal"] = values
                let historyAnalysis = try MealAnalysis.decode(String(data: JSONSerialization.data(withJSONObject: object), encoding: .utf8)!)
                let attachment = try PhotoAttachment.prepare(data: image, filename: "history-\(offset).jpg", capturedAt: date)
                _ = try store.insert(analysis: historyAnalysis, attachment: attachment, capturedAt: date)
            }
        }
        return store
    }
}
#endif

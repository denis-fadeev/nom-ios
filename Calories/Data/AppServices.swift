import Foundation

@MainActor
enum AppServices {
    private static let liveStore = Result { try MealStore.make() }
    #if DEBUG
    static var testingStore: MealStore?
    #endif
    static func store() throws -> MealStore {
        #if DEBUG
        if let testingStore { return testingStore }
        #endif
        return try liveStore.get()
    }
}

import Foundation
import SwiftData

/// Persisted with the meal mutation. A record can outlive a deleted meal until
/// HealthKit acknowledges removal of the samples we might have written.
@Model
final class HealthMealSync {
    var mealID: UUID = UUID()
    var revision: Int = 1
    var pending: Bool = true
    var updatedAt: Date = Date()
    var registeredTypes: [String] = []
    var remainingTypes: [String]?

    init(mealID: UUID) {
        self.mealID = mealID
    }

    func markChanged() {
        revision += 1
        pending = true
        updatedAt = .now
        remainingTypes = nil
    }
}

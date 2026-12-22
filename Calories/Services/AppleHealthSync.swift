import Foundation
import HealthKit
import Observation
import SwiftData

@MainActor
@Observable
final class AppleHealthSync {
    private static let enabledKey = "appleHealthNutritionSync"
    private let health = HKHealthStore()
    private var requestedAnotherPass = false
    private(set) var isEnabled = UserDefaults.standard.bool(forKey: enabledKey)
    private(set) var isSyncing = false
    private(set) var hasFailedWrites = false
    private(set) var needsWriteAccess = false
    let isAvailable = HKHealthStore.isHealthDataAvailable()

    private let types = Dictionary(uniqueKeysWithValues: HealthNutrition.units.keys.map { ($0, HKQuantityType($0)) })

    func enable() async throws {
        guard isAvailable else { return }
        try await health.requestAuthorization(toShare: Set(types.values.map { $0 as HKSampleType }), read: [])
        refreshAccess()
        guard hasWriteAccess else { return }
        isEnabled = true
        UserDefaults.standard.set(true, forKey: Self.enabledKey)
    }

    func pause() {
        isEnabled = false
        UserDefaults.standard.set(false, forKey: Self.enabledKey)
    }

    private(set) var hasWriteAccess = false

    func refreshAccess() {
        hasWriteAccess = types.values.contains { health.authorizationStatus(for: $0) == .sharingAuthorized }
        needsWriteAccess = types.values.contains { health.authorizationStatus(for: $0) != .sharingAuthorized }
    }

    func markChanged(_ id: UUID, deleted: Bool = false, in context: ModelContext) throws {
        let records = FetchDescriptor<HealthMealSync>(predicate: #Predicate { $0.mealID == id })
        if let record = try context.fetch(records).first {
            record.markChanged()
        } else if isEnabled && !deleted {
            context.insert(HealthMealSync(mealID: id))
        }
    }

    /// Previously synced meals are left alone, including samples the user chose to remove in Health.
    func queuePastMeals(in context: ModelContext) throws -> Set<UUID> {
        let records = try context.fetch(FetchDescriptor<HealthMealSync>())
        let existingIDs = Set(records.map(\.mealID))
        let completed = Set(records.filter { !$0.pending }.map(\.mealID))
        let meals = try context.fetch(FetchDescriptor<Meal>())
        for meal in meals where !existingIDs.contains(meal.id) {
            context.insert(HealthMealSync(mealID: meal.id))
        }
        return Set(meals.map(\.id)).subtracting(completed)
    }

    func sync(in store: MealStore) async {
        guard isAvailable, isEnabled else { return }
        if isSyncing {
            requestedAnotherPass = true
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        repeat {
            requestedAnotherPass = false
            hasFailedWrites = false
            do {
                try await syncPass(in: store)
            } catch is CancellationError {
                return
            } catch {
                hasFailedWrites = true
            }
        } while requestedAnotherPass && isEnabled && !Task.isCancelled
    }

    private func syncPass(in store: MealStore) async throws {
        let authorized = types.filter { health.authorizationStatus(for: $0.value) == .sharingAuthorized }
        hasWriteAccess = !authorized.isEmpty
        needsWriteAccess = authorized.count != types.count
        let context = store.context
        let pending = FetchDescriptor<HealthMealSync>(predicate: #Predicate { $0.pending },
                                                    sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
        for record in try context.fetch(pending) {
            try Task.checkCancellation()
            guard isEnabled else { return }
            do {
                try await syncMeal(record, authorized: authorized, in: store)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                hasFailedWrites = true
            }
        }
    }

    private func syncMeal(
        _ record: HealthMealSync,
        authorized: [HKQuantityTypeIdentifier: HKQuantityType],
        in store: MealStore
    ) async throws {
        guard record.pending else { return }
        let context = store.context
        let id = record.mealID
        let revision = record.revision
        let meal = try context.fetch(FetchDescriptor<Meal>(predicate: #Predicate { $0.id == id })).first
        let capturedAt = meal?.capturedAt
        let quantities = meal.map(HealthNutrition.quantities(for:)) ?? [:]
        var registered = Set(record.registeredTypes)
        var remaining = Set(record.remainingTypes ?? Array(registered.union(quantities.keys.map(\.rawValue))))
        var samples: [HKQuantitySample] = []
        var removed: [(key: String, type: HKQuantityType)] = []

        for key in remaining.sorted() {
            let identifier = HKQuantityTypeIdentifier(rawValue: key)
            guard let type = authorized[identifier] else { continue }
            if let value = quantities[identifier], let capturedAt, let unit = HealthNutrition.units[identifier] {
                samples.append(HKQuantitySample(type: type, quantity: HKQuantity(unit: unit, doubleValue: value),
                                                start: capturedAt, end: capturedAt, metadata: [
                                                    HKMetadataKeySyncIdentifier: syncID(mealID: id, type: key),
                                                    HKMetadataKeySyncVersion: NSNumber(value: revision)
                                                ]))
                registered.insert(key)
            } else {
                removed.append((key, type))
            }
        }

        if !samples.isEmpty {
            // Record possible writes first: Health may accept them even if iOS
            // suspends us before we can acknowledge the result locally.
            record.registeredTypes = registered.sorted()
            try store.save()
            try await health.save(samples)
            guard record.revision == revision else { return }
            remaining.subtract(samples.map(\.quantityType.identifier))
            record.remainingTypes = remaining.sorted()
            try store.save()
        }
        for (key, type) in removed {
            try Task.checkCancellation()
            guard isEnabled, record.revision == revision else { return }
            let ownSamples = NSCompoundPredicate(andPredicateWithSubpredicates: [
                HKQuery.predicateForObjects(from: HKSource.default()),
                HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: [syncID(mealID: id, type: key)])
            ])
            _ = try await health.deleteObjects(of: type, predicate: ownSamples)
            guard record.revision == revision else { return }
            registered.remove(key)
            remaining.remove(key)
            record.registeredTypes = registered.sorted()
            record.remainingTypes = remaining.sorted()
            try store.save()
        }

        guard remaining.isEmpty else { return }
        if meal == nil {
            context.delete(record)
        } else {
            record.pending = false
            record.remainingTypes = nil
        }
        try store.save()
    }

    private func syncID(mealID: UUID, type: String) -> String {
        "org.example.mealdiary.meals.\(mealID.uuidString).\(type)"
    }
}

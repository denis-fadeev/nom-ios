import Foundation
import SwiftData

struct ImportOutcome: Sendable {
    let mealID: UUID?
    let mealName: String?
    let inserted: Bool
    let nutrition: Nutrition
    let fiber: Double?
    let remaining: Double
    let capturedToday: Bool
    let question: String?

    var calories: Double { nutrition.calories }

    var message: String {
        guard inserted else { return "This meal is already logged. No duplicate was added." }
        let balance = remaining >= 0
            ? "\(Int(remaining.rounded())) kcal left today"
            : "\(Int(remaining.rounded())) kcal over today’s target".replacingOccurrences(of: "-", with: "−")
        return capturedToday ? "≈\(Int(calories.rounded())) kcal added · \(balance)" : "Past meal added · \(balance)"
    }
}

/// App Intents run in the app target. A single MainActor context serializes both UI edits and imports.
/// There is no await between the deduplication check and save.
@MainActor
final class MealStore {
    let container: ModelContainer
    let context: ModelContext
    let healthSync: AppleHealthSync?
    private var referencePhotoDownloads: Set<UUID> = []
    private let allowsReferencePhotos: Bool

    init(container: ModelContainer, healthSync: AppleHealthSync? = nil, allowsReferencePhotos: Bool = false) {
        self.container = container
        context = container.mainContext
        context.autosaveEnabled = false
        self.healthSync = healthSync
        self.allowsReferencePhotos = allowsReferencePhotos
    }

    static var schema: Schema { Schema([Meal.self, ImportReceipt.self, DailyTargets.self, HealthMealSync.self]) }

    static func make(inMemory: Bool = false, url: URL? = nil) throws -> MealStore {
        let schema = Self.schema
        let configuration: ModelConfiguration
        if let url {
            configuration = ModelConfiguration("Calories", schema: schema, url: url, cloudKitDatabase: .none)
        } else {
            configuration = ModelConfiguration("Calories", schema: schema, isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none)
        }
        let healthSync = inMemory || url != nil ? nil : AppleHealthSync()
        return try MealStore(container: ModelContainer(for: schema, configurations: [configuration]),
                             healthSync: healthSync, allowsReferencePhotos: !inMemory && url == nil)
    }

    func targets(on date: Date = .now, calendar: Calendar = .autoupdatingCurrent) throws -> DailyTargets {
        let history = try context.fetch(FetchDescriptor<DailyTargets>())
        if let existing = DailyTargets.applicable(in: history, on: date, calendar: calendar) { return existing }
        let defaults = DailyTargets()
        context.insert(defaults)
        try save()
        return defaults
    }

    func hasImported(key: String, digest: String) throws -> Bool {
        var query = FetchDescriptor<ImportReceipt>(predicate: #Predicate { $0.captureKey == key || $0.photoDigest == digest })
        query.fetchLimit = 1
        return try !context.fetch(query).isEmpty
    }

    func totals(on date: Date, calendar: Calendar = .autoupdatingCurrent) throws -> Nutrition {
        let interval = DiaryDay.interval(containing: date, calendar: calendar)
        let start = interval.start
        let end = interval.end
        let meals = try context.fetch(FetchDescriptor<Meal>(predicate: #Predicate { $0.capturedAt >= start && $0.capturedAt < end }))
        return meals.reduce(Nutrition()) { $0 + $1.nutrition }
    }

    func insert(analysis: MealAnalysis, attachment: PhotoAttachment, capturedAt: Date, now: Date = .now, calendar: Calendar = .autoupdatingCurrent) throws -> ImportOutcome {
        try insert(analysis: analysis, photo: attachment.thumbnail, captureKey: attachment.captureKey,
                   digest: attachment.digest, capturedAt: capturedAt, now: now, calendar: calendar)
    }

    func insert(analysis: MealAnalysis, photo: Data?, captureKey: String, digest: String,
                capturedAt: Date, now: Date = .now, calendar: Calendar = .autoupdatingCurrent,
                mealID: UUID? = nil, inputText: String? = nil, sources: [MealAnalysis.Source] = [],
                referencePhoto: MealReferencePhoto? = nil) throws -> ImportOutcome {
        guard capturedAt.timeIntervalSince1970.isFinite, capturedAt <= now.addingTimeInterval(300) else {
            throw MealImportError.invalid("The photo date is in the future. Pass Date Taken from the original photo.")
        }
        let target = try targets(on: now, calendar: calendar).calories
        if try hasImported(key: captureKey, digest: digest) {
            return ImportOutcome(mealID: nil, mealName: nil, inserted: false, nutrition: Nutrition(), fiber: nil,
                                 remaining: target - (try totals(on: now, calendar: calendar)).calories,
                                 capturedToday: DiaryDay.contains(capturedAt, inDayOf: now, calendar: calendar), question: nil)
        }
        let meal = try Meal(analysis: analysis, capturedAt: capturedAt, photo: photo, sources: sources)
        if let mealID { meal.id = mealID }
        meal.inputText = inputText
        if photo == nil, inputText != nil || referencePhoto != nil {
            meal.referencePhotoSearchCompleted = false
            if let referencePhoto { meal.referencePhotoRequestData = try? JSONEncoder().encode(referencePhoto) }
        }
        context.insert(meal)
        context.insert(ImportReceipt(captureKey: captureKey, photoDigest: digest, mealID: meal.id))
        // Calculate before save so a read failure also rolls back the complete operation.
        do {
            let total = try totals(on: now, calendar: calendar)
            try healthSync?.markChanged(meal.id, in: context)
            try context.save()
            requestReferencePhoto(for: meal)
            scheduleHealthSync()
            return ImportOutcome(mealID: meal.id, mealName: meal.name, inserted: true, nutrition: meal.nutrition, fiber: meal.fiber,
                                 remaining: target - total.calories,
                                 capturedToday: DiaryDay.contains(capturedAt, inDayOf: now, calendar: calendar),
                                 question: meal.clarification?.question)
        } catch {
            context.rollback()
            throw error
        }
    }

    func requestReferencePhoto(for meal: Meal) {
        guard allowsReferencePhotos, meal.listPhotoData == nil, meal.referencePhotoSearchCompleted == false,
              referencePhotoDownloads.insert(meal.id).inserted else { return }
        let id = meal.id
        let date = meal.capturedAt
        let name = meal.name
        let components = meal.components
        let isEdited = meal.isEdited
        let requestData = meal.referencePhotoRequestData
        let candidate = requestData.flatMap { try? JSONDecoder().decode(MealReferencePhoto.self, from: $0) }
        // Use the analyzed food name, never the raw description or a manually changed title.
        let dish = isEdited ? components.first : name
        Task { [weak self] in
            guard let self else { return }
            defer { referencePhotoDownloads.remove(id) }
            do {
                var photo = try? await candidate?.download(capturedAt: date)
                try Task.checkCancellation()
                if photo == nil, let dish, ChatGPTAccount.shared.isConnected {
                    let selected = try await ChatGPTAccount.shared.findReferencePhoto(dish: dish)
                    photo = try await selected?.download(capturedAt: date)
                } else if photo == nil, dish != nil {
                    // Leave the request available after the account reconnects.
                    return
                }
                let descriptor = FetchDescriptor<Meal>(predicate: #Predicate { $0.id == id })
                guard let saved = try context.fetch(descriptor).first, saved.listPhotoData == nil,
                      saved.referencePhotoSearchCompleted == false,
                      saved.referencePhotoRequestData == requestData, saved.name == name,
                      saved.components == components, saved.isEdited == isEdited else { return }
                let credit = try photo.map { try JSONEncoder().encode($0.credit) }
                saved.referencePhotoData = photo?.data
                saved.referencePhotoCreditData = credit
                saved.referencePhotoRequestData = nil
                saved.referencePhotoSearchCompleted = true
                try save()
            } catch {
                // The saved diary entry remains available while a network failure can retry on appearance.
            }
        }
    }

    func mealAwaitingRecalculation(id: UUID, requestID: UUID) throws -> Meal? {
        var query = FetchDescriptor<Meal>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        guard let meal = try context.fetch(query).first, meal.lastRecalculationID != requestID else { return nil }
        return meal
    }

    func applyRecalculation(id: UUID, requestID: UUID, comment: String, analysis: MealAnalysis,
                            sources: [MealAnalysis.Source]) throws {
        guard let meal = try mealAwaitingRecalculation(id: id, requestID: requestID) else { return }
        do {
            try meal.applyAnalysis(analysis, sources: sources)
            meal.lastRecalculationID = requestID
            meal.lastRecalculationComment = comment
            try healthSync?.markChanged(id, in: context)
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        scheduleHealthSync()
    }

    func edit(_ meal: Meal, name: String, nutrition: Nutrition, fiber: Double?, capturedAt: Date) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 100, capturedAt <= Date.now.addingTimeInterval(300) else {
            throw MealImportError.invalid("Check the meal name and time.")
        }
        _ = try nutrition.validated()
        try MealAnalysis.validateFiber(fiber)
        try healthSync?.markChanged(meal.id, in: context)
        if meal.nutrition != nutrition || meal.fiber != fiber {
            // Optional estimates describe the previous meal quantities. The editor
            // changes the totals without enough detail to recompute the rest.
            meal.additionalNutrientsData = nil
        }
        meal.name = trimmed
        meal.capturedAt = capturedAt
        meal.calories = nutrition.calories
        meal.protein = nutrition.protein
        meal.fat = nutrition.fat
        meal.carbs = nutrition.carbs
        meal.fiber = fiber
        meal.isEdited = true
        meal.clarificationResolved = true
        try save()
        scheduleHealthSync()
    }

    func resolve(_ meal: Meal, option: MealAnalysis.Option?) throws {
        if let option {
            _ = try option.nutrition.validated()
            try MealAnalysis.validateFiber(option.fiber_g)
            let nutrients = try Meal.encodeAdditionalNutrients(option.additional_nutrients)
            try healthSync?.markChanged(meal.id, in: context)
            meal.calories = option.calories
            meal.protein = option.protein_g
            meal.fat = option.fat_g
            meal.carbs = option.carbs_g
            meal.fiber = option.fiber_g
            meal.additionalNutrientsData = nutrients
            meal.isEdited = true
        }
        meal.clarificationResolved = true
        try save()
        if option != nil { scheduleHealthSync() }
    }

    func repeatMeal(_ meal: Meal, now: Date = .now) throws {
        // An intentional repeat has its own identity and bypasses photo import deduplication.
        let repeated = Meal(repeating: meal, at: now)
        try healthSync?.markChanged(repeated.id, in: context)
        context.insert(repeated)
        try save()
        scheduleHealthSync()
    }

    func delete(_ meal: Meal) throws {
        let id = meal.id
        let receipts = try context.fetch(FetchDescriptor<ImportReceipt>(predicate: #Predicate { $0.mealID == id }))
        try healthSync?.markChanged(id, deleted: true, in: context)
        for receipt in receipts {
            receipt.mealID = nil
        }
        context.delete(meal)
        try save()
        scheduleHealthSync()
    }

    func syncHealth() async {
        await healthSync?.sync(in: self)
    }

    enum HistorySyncResult {
        case upToDate, completed(Int), limitedAccess, incomplete
    }

    func syncPastMealsToHealth() async throws -> HistorySyncResult {
        guard let healthSync, healthSync.isEnabled, !healthSync.isSyncing else { return .incomplete }
        let requested = try healthSync.queuePastMeals(in: context)
        guard !requested.isEmpty else { return .upToDate }
        try save()
        await healthSync.sync(in: self)
        guard !healthSync.hasFailedWrites, healthSync.isEnabled, !Task.isCancelled else { return .incomplete }
        let completed = try context.fetch(FetchDescriptor<HealthMealSync>(predicate: #Predicate { !$0.pending }))
        if requested.isSubset(of: Set(completed.map(\.mealID))) { return .completed(requested.count) }
        return healthSync.needsWriteAccess ? .limitedAccess : .incomplete
    }

    private func scheduleHealthSync() {
        guard healthSync?.isEnabled == true else { return }
        Task { await syncHealth() }
    }

    func updateTargets(_ nutrition: Nutrition, fiber: Double? = nil,
                       now: Date = .now, calendar: Calendar = .autoupdatingCurrent) throws {
        _ = try nutrition.validated()
        if let fiber {
            try MealAnalysis.validateFiber(fiber)
            guard fiber > 0 else { throw MealImportError.invalid("The fiber target must be greater than zero.") }
        }
        guard nutrition.calories > 0 else { throw MealImportError.invalid("The daily calorie target must be greater than zero.") }
        let previous = try targets(on: now, calendar: calendar)
        let nextFiber = fiber ?? previous.fiber
        guard previous.nutrition != nutrition || previous.fiber != nextFiber else { return }
        let day = DiaryDay.start(for: now, calendar: calendar)
        let targets: DailyTargets
        if previous.effectiveFrom == day {
            // Multiple saves in one diary day replace only that day's goals.
            targets = previous
        } else {
            targets = DailyTargets()
            targets.key = UUID().uuidString
            targets.effectiveFrom = day
            context.insert(targets)
        }
        targets.calories = nutrition.calories
        targets.protein = nutrition.protein
        targets.fat = nutrition.fat
        targets.carbs = nutrition.carbs
        targets.fiber = nextFiber
        try save()
    }

    func save() throws {
        do { try context.save() }
        catch { context.rollback(); throw error }
    }
}

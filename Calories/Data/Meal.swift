import Foundation
import SwiftData

@Model
final class Meal {
    var id: UUID = UUID()
    var capturedAt: Date = Date()
    var importedAt: Date = Date()
    var name: String = ""
    var summary: String = ""
    var analysisSourcesData: Data?
    var inputText: String?
    var lastRecalculationID: UUID?
    var lastRecalculationComment: String?
    var calories: Double = 0
    var protein: Double = 0
    var fat: Double = 0
    var carbs: Double = 0
    var fiber: Double?
    var additionalNutrientsData: Data?
    var confidence: String = "medium"
    var calorieMin: Double = 0
    var calorieMax: Double = 0
    var components: [String] = []
    var clarificationData: Data?
    var clarificationResolved: Bool = false
    var isEdited: Bool = false
    @Attribute(.externalStorage) var photoData: Data?
    @Attribute(.externalStorage) var referencePhotoData: Data?
    var referencePhotoRequestData: Data?
    var referencePhotoCreditData: Data?
    // Only newly queued searches are false. Older entries leave this unset.
    var referencePhotoSearchCompleted: Bool?

    init(analysis: MealAnalysis, capturedAt: Date, photo: Data?, sources: [MealAnalysis.Source] = []) throws {
        self.capturedAt = capturedAt
        photoData = photo
        try applyAnalysis(analysis, sources: sources)
    }

    func applyAnalysis(_ analysis: MealAnalysis, sources: [MealAnalysis.Source]) throws {
        let sourcesData = sources.isEmpty ? nil : try JSONEncoder().encode(sources)
        let nutrientsData = try Self.encodeAdditionalNutrients(analysis.additional_nutrients)
        let questionData = try analysis.actionableClarification.map { try JSONEncoder().encode($0) }
        name = analysis.name
        summary = analysis.summary
        analysisSourcesData = sourcesData
        calories = analysis.calories
        protein = analysis.protein_g
        fat = analysis.fat_g
        carbs = analysis.carbs_g
        fiber = analysis.fiber_g
        additionalNutrientsData = nutrientsData
        confidence = analysis.confidence.rawValue
        calorieMin = analysis.calorie_range.min
        calorieMax = analysis.calorie_range.max
        components = analysis.components
        clarificationData = questionData
        clarificationResolved = false
        isEdited = false
    }

    init(repeating meal: Meal, at date: Date) {
        capturedAt = date
        importedAt = date
        name = meal.name
        summary = meal.summary
        analysisSourcesData = meal.analysisSourcesData
        inputText = meal.inputText
        lastRecalculationComment = meal.lastRecalculationComment
        calories = meal.calories
        protein = meal.protein
        fat = meal.fat
        carbs = meal.carbs
        fiber = meal.fiber
        additionalNutrientsData = meal.additionalNutrientsData
        confidence = meal.confidence
        calorieMin = meal.calorieMin
        calorieMax = meal.calorieMax
        components = meal.components
        clarificationData = meal.clarificationData
        clarificationResolved = meal.clarificationResolved
        isEdited = meal.isEdited
        photoData = meal.photoData
        referencePhotoData = meal.referencePhotoData
        referencePhotoRequestData = meal.referencePhotoRequestData
        referencePhotoCreditData = meal.referencePhotoCreditData
        referencePhotoSearchCompleted = meal.referencePhotoSearchCompleted
    }

    var listPhotoData: Data? { photoData ?? referencePhotoData }

    var referencePhotoCredit: MealReferencePhoto.Credit? {
        guard let referencePhotoCreditData else { return nil }
        return try? JSONDecoder().decode(MealReferencePhoto.Credit.self, from: referencePhotoCreditData)
    }

    var nutrition: Nutrition { .init(calories: calories, protein: protein, fat: fat, carbs: carbs) }

    var analysisSources: [MealAnalysis.Source] {
        guard let analysisSourcesData else { return [] }
        return (try? JSONDecoder().decode([MealAnalysis.Source].self, from: analysisSourcesData)) ?? []
    }

    var additionalNutrients: [String: Double] {
        guard let additionalNutrientsData else { return [:] }
        return (try? JSONDecoder().decode([String: Double].self, from: additionalNutrientsData)) ?? [:]
    }

    static func encodeAdditionalNutrients(_ nutrients: [String: Double]?) throws -> Data? {
        guard let nutrients, !nutrients.isEmpty else { return nil }
        return try JSONEncoder().encode(nutrients)
    }

    var clarification: MealAnalysis.Clarification? {
        guard !clarificationResolved, let clarificationData else { return nil }
        return try? JSONDecoder().decode(MealAnalysis.Clarification.self, from: clarificationData)
    }
}

/// Kept when a meal is deleted so a delayed retry cannot silently restore it.
/// Contains only deduplication metadata, not the photo or nutritional data.
@Model
final class ImportReceipt {
    var captureKey: String = ""
    var photoDigest: String = ""
    var mealID: UUID?

    init(captureKey: String, photoDigest: String, mealID: UUID) {
        self.captureKey = captureKey
        self.photoDigest = photoDigest
        self.mealID = mealID
    }
}

@Model
final class DailyTargets {
    static let defaultFiber: Double = 28
    var key: String = "daily-targets"
    var calories: Double = 2100
    var protein: Double = 120
    var fat: Double = 70
    var carbs: Double = 248
    var fiber: Double = 28
    /// A nil date is the legacy baseline, retained for every day before the first change.
    var effectiveFrom: Date?

    init() {}
    var nutrition: Nutrition { .init(calories: calories, protein: protein, fat: fat, carbs: carbs) }

    static func applicable(in history: [DailyTargets], on date: Date,
                           calendar: Calendar = .autoupdatingCurrent) -> DailyTargets? {
        let day = DiaryDay.start(for: date, calendar: calendar)
        return history.filter { $0.effectiveFrom.map { $0 <= day } ?? true }
            .max { ($0.effectiveFrom ?? .distantPast) < ($1.effectiveFrom ?? .distantPast) }
    }
}

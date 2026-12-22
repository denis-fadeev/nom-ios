import CoreFoundation
import Foundation

/// Optional, meal-wide estimates. A missing value stays missing throughout import and sync.
enum AdditionalNutrient: String, CaseIterable, Sendable {
    case sugar = "sugar_g"
    case saturatedFat = "saturated_fat_g"
    case monounsaturatedFat = "monounsaturated_fat_g"
    case polyunsaturatedFat = "polyunsaturated_fat_g"
    case cholesterol = "cholesterol_mg"
    case caffeine = "caffeine_mg"
    case water = "water_ml"
    case sodium = "sodium_mg"
    case potassium = "potassium_mg"
    case calcium = "calcium_mg"
    case iron = "iron_mg"
    case magnesium = "magnesium_mg"
    case phosphorus = "phosphorus_mg"
    case zinc = "zinc_mg"
    case chloride = "chloride_mg"
    case chromium = "chromium_mcg"
    case copper = "copper_mg"
    case iodine = "iodine_mcg"
    case manganese = "manganese_mg"
    case molybdenum = "molybdenum_mcg"
    case selenium = "selenium_mcg"
    case vitaminA = "vitamin_a_mcg"
    case vitaminC = "vitamin_c_mg"
    case vitaminD = "vitamin_d_mcg"
    case vitaminE = "vitamin_e_mg"
    case vitaminK = "vitamin_k_mcg"
    case thiamin = "thiamin_mg"
    case riboflavin = "riboflavin_mg"
    case niacin = "niacin_mg"
    case pantothenicAcid = "pantothenic_acid_mg"
    case vitaminB6 = "vitamin_b6_mg"
    case biotin = "biotin_mcg"
    case folate = "folate_mcg"
    case vitaminB12 = "vitamin_b12_mcg"

    private var maximum: Double {
        switch self {
        case .sugar, .saturatedFat, .monounsaturatedFat, .polyunsaturatedFat: 1_500
        case .water: 10_000
        case .caffeine: 2_000
        default: 100_000
        }
    }

    /// Ignore unreliable optional fields rather than reject an otherwise usable meal.
    static func validated(_ raw: Any?, fat: Double, carbs: Double, fiber: Double?) -> [String: Double]? {
        guard let raw = raw as? [String: Any] else { return nil }
        var values: [String: Double] = [:]
        for (key, value) in raw {
            guard let nutrient = Self(rawValue: key), let number = value as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite, (0...nutrient.maximum).contains(number.doubleValue) else { continue }
            values[key] = number.doubleValue
        }
        // Estimates sometimes round each value independently. Keep the totals as the
        // source of truth when the breakdown disagrees with them.
        let fatKeys = [Self.saturatedFat.rawValue, Self.monounsaturatedFat.rawValue, Self.polyunsaturatedFat.rawValue]
        if fatKeys.compactMap({ values[$0] }).reduce(0, +) > fat {
            for key in fatKeys { values.removeValue(forKey: key) }
        }
        if let sugar = values[Self.sugar.rawValue], sugar + (fiber ?? 0) > carbs {
            values.removeValue(forKey: Self.sugar.rawValue)
        }
        return values.isEmpty ? nil : values
    }
}

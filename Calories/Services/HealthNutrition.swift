import HealthKit

enum HealthNutrition {
    static let units: [HKQuantityTypeIdentifier: HKUnit] = {
        var units: [HKQuantityTypeIdentifier: HKUnit] = [
            .dietaryEnergyConsumed: .kilocalorie(),
            .dietaryProtein: .gram(),
            .dietaryFatTotal: .gram(),
            .dietaryCarbohydrates: .gram(),
            .dietaryFiber: .gram()
        ]
        for nutrient in AdditionalNutrient.allCases {
            units[nutrient.healthType] = nutrient.healthUnit
        }
        return units
    }()

    @MainActor
    static func quantities(for meal: Meal) -> [HKQuantityTypeIdentifier: Double] {
        var values: [HKQuantityTypeIdentifier: Double] = [
            .dietaryEnergyConsumed: meal.calories,
            .dietaryProtein: meal.protein,
            .dietaryFatTotal: meal.fat,
            .dietaryCarbohydrates: meal.carbs
        ]
        values[.dietaryFiber] = meal.fiber
        for (key, value) in meal.additionalNutrients {
            guard let nutrient = AdditionalNutrient(rawValue: key) else { continue }
            values[nutrient.healthType] = value
        }
        return values.filter { $0.value.isFinite && $0.value >= 0 }
    }
}

private extension AdditionalNutrient {
    var healthUnit: HKUnit {
        if rawValue.hasSuffix("_mg") { return .gramUnit(with: .milli) }
        if rawValue.hasSuffix("_mcg") { return .gramUnit(with: .micro) }
        if rawValue.hasSuffix("_ml") { return .literUnit(with: .milli) }
        return .gram()
    }

    var healthType: HKQuantityTypeIdentifier {
        switch self {
        case .sugar: .dietarySugar
        case .saturatedFat: .dietaryFatSaturated
        case .monounsaturatedFat: .dietaryFatMonounsaturated
        case .polyunsaturatedFat: .dietaryFatPolyunsaturated
        case .cholesterol: .dietaryCholesterol
        case .caffeine: .dietaryCaffeine
        case .water: .dietaryWater
        case .sodium: .dietarySodium
        case .potassium: .dietaryPotassium
        case .calcium: .dietaryCalcium
        case .iron: .dietaryIron
        case .magnesium: .dietaryMagnesium
        case .phosphorus: .dietaryPhosphorus
        case .zinc: .dietaryZinc
        case .chloride: .dietaryChloride
        case .chromium: .dietaryChromium
        case .copper: .dietaryCopper
        case .iodine: .dietaryIodine
        case .manganese: .dietaryManganese
        case .molybdenum: .dietaryMolybdenum
        case .selenium: .dietarySelenium
        case .vitaminA: .dietaryVitaminA
        case .vitaminC: .dietaryVitaminC
        case .vitaminD: .dietaryVitaminD
        case .vitaminE: .dietaryVitaminE
        case .vitaminK: .dietaryVitaminK
        case .thiamin: .dietaryThiamin
        case .riboflavin: .dietaryRiboflavin
        case .niacin: .dietaryNiacin
        case .pantothenicAcid: .dietaryPantothenicAcid
        case .vitaminB6: .dietaryVitaminB6
        case .biotin: .dietaryBiotin
        case .folate: .dietaryFolate
        case .vitaminB12: .dietaryVitaminB12
        }
    }
}

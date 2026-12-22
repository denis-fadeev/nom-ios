import Foundation

struct Nutrition: Equatable, Sendable {
    var calories: Double = 0
    var protein: Double = 0
    var fat: Double = 0
    var carbs: Double = 0

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(calories: lhs.calories + rhs.calories,
             protein: lhs.protein + rhs.protein,
             fat: lhs.fat + rhs.fat,
             carbs: lhs.carbs + rhs.carbs)
    }

    func validated() throws -> Self {
        guard calories.isFinite, (0...10_000).contains(calories),
              [protein, fat, carbs].allSatisfy({ $0.isFinite && (0...1_500).contains($0) }) else {
            throw MealImportError.invalid("Calories and macros must be nonnegative numbers within the supported limits.")
        }
        return self
    }
}

/// A daily fiber total must distinguish a measured zero from missing older estimates.
struct DailyFiberSummary: Equatable, Sendable {
    let grams: Double?
    let knownMeals: Int
    let totalMeals: Int

    init(_ values: [Double?]) {
        let known = values.compactMap { $0 }
        totalMeals = values.count
        knownMeals = known.count
        grams = !values.isEmpty && known.isEmpty ? nil : known.reduce(0, +)
    }

    var isPartial: Bool { knownMeals > 0 && knownMeals < totalMeals }
}

enum MealImportError: LocalizedError, Equatable {
    case invalid(String)
    case unusableImage(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let reason): "Meal not added. \(reason)"
        case .unusableImage(let reason): "Meal not added: \(reason)"
        }
    }
}

enum NutritionInput {
    static func number(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
    }
    static func text(_ number: Double) -> String {
        number.formatted(.number.locale(AppFormat.locale).grouping(.never).precision(.fractionLength(0...1)))
    }
}

enum NutritionDisplay {
    static func wholeGrams(_ number: Double) -> String {
        number.rounded().formatted(.number.locale(AppFormat.locale).grouping(.never))
    }
}

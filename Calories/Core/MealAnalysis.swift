import Foundation

/// Versioned transport contract. Dates, IDs and photo bytes belong to the caller, never the model.
struct MealAnalysis: Codable, Equatable, Sendable {
    enum Confidence: String, Codable, Sendable { case low, medium, high }

    struct Source: Codable, Equatable, Sendable {
        let title: String
        let url: URL

        init?(url: String, title: String?) {
            guard url.utf8.count <= 2_048, let link = URL(string: url),
                  link.scheme?.lowercased() == "https", let host = link.host,
                  link.user == nil, link.password == nil else { return nil }
            let label = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.title = label.isEmpty ? host : String(label.prefix(160))
            self.url = link
        }
    }

    struct CalorieRange: Codable, Equatable, Sendable {
        let min: Double
        let max: Double
    }

    struct Option: Codable, Equatable, Sendable {
        let label: String
        let calories: Double
        let protein_g: Double
        let fat_g: Double
        let carbs_g: Double
        let fiber_g: Double?
        var additional_nutrients: [String: Double]? = nil
        var nutrition: Nutrition { .init(calories: calories, protein: protein_g, fat: fat_g, carbs: carbs_g) }
    }

    struct Clarification: Codable, Equatable, Sendable {
        let question: String
        let options: [Option]
    }

    let name: String
    let summary: String
    let calories: Double
    let protein_g: Double
    let fat_g: Double
    let carbs_g: Double
    let fiber_g: Double?
    let components: [String]
    let confidence: Confidence
    let calorie_range: CalorieRange
    let clarification: Clarification?
    var additional_nutrients: [String: Double]? = nil

    var nutrition: Nutrition { .init(calories: calories, protein: protein_g, fat: fat_g, carbs: carbs_g) }

    /// A question only earns attention when it could change the estimate substantially.
    var actionableClarification: Clarification? {
        guard let clarification, calorie_range.max - calorie_range.min > 300,
              clarification.options.contains(where: { abs($0.calories - calories) >= 200 }) else { return nil }
        return clarification
    }

    static func decode(_ text: String) throws -> Self {
        let data = Data(text.utf8)
        guard !data.isEmpty, data.count <= 32_768 else {
            throw MealImportError.invalid("Provide a JSON response of up to 32 KB.")
        }
        do {
            let raw = try JSONSerialization.jsonObject(with: data)
            let root = try object(raw, keys: ["schema_version", "status", "meal", "reason"])
            guard let version = root["schema_version"] as? NSNumber,
                  CFGetTypeID(version) != CFBooleanGetTypeID(), version.doubleValue == 1 else {
                throw MealImportError.invalid("Expected schema_version = 1. Update the prompt in your shortcut.")
            }
            guard let status = root["status"] as? String else { throw shapeError }
            if status == "unusable_image" {
                guard root["meal"] is NSNull, let reason = root["reason"] as? String,
                      validText(reason, max: 300) else { throw shapeError }
                throw MealImportError.unusableImage(reason)
            }
            guard status == "ok", root["reason"] is NSNull else { throw shapeError }
            var meal = try object(root["meal"] as Any, keys: [
                "name", "summary", "calories", "protein_g", "fat_g", "carbs_g",
                "components", "confidence", "calorie_range", "clarification"
            ], optionalKeys: ["fiber_g", "additional_nutrients"])
            try validateFiberField(in: meal)
            sanitizeAdditionalNutrients(in: &meal)
            _ = try object(meal["calorie_range"] as Any, keys: ["min", "max"])
            if !(meal["clarification"] is NSNull) {
                var question = try object(meal["clarification"] as Any, keys: ["question", "options"])
                guard let options = question["options"] as? [Any], (2...3).contains(options.count) else { throw shapeError }
                question["options"] = try options.map { option in
                    var values = try object(option, keys: ["label", "calories", "protein_g", "fat_g", "carbs_g"],
                                            optionalKeys: ["fiber_g", "additional_nutrients"])
                    try validateFiberField(in: values)
                    sanitizeAdditionalNutrients(in: &values)
                    return values
                }
                meal["clarification"] = question
            }
            let decoded = try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: meal))
            _ = try decoded.nutrition.validated()
            guard validText(decoded.name, max: 100), validText(decoded.summary, max: 500),
                  decoded.components.count <= 12,
                  decoded.components.allSatisfy({ validText($0, max: 100) }),
                  decoded.calorie_range.min.isFinite, decoded.calorie_range.max.isFinite,
                  0 <= decoded.calorie_range.min, decoded.calorie_range.min <= decoded.calories,
                  decoded.calories <= decoded.calorie_range.max, decoded.calorie_range.max <= 10_000 else {
                throw MealImportError.invalid("Check the name, components and calorie range: min ≤ calories ≤ max.")
            }
            if let question = decoded.clarification {
                guard validText(question.question, max: 180),
                      Set(question.options.map(\.label)).count == question.options.count else { throw shapeError }
                for option in question.options {
                    _ = try option.nutrition.validated()
                    guard validText(option.label, max: 80),
                          option.calories >= decoded.calorie_range.min,
                          option.calories <= decoded.calorie_range.max else { throw shapeError }
                }
            }
            return decoded
        } catch let error as MealImportError {
            throw error
        } catch {
            throw Self.shapeError
        }
    }

    private static var shapeError: MealImportError {
        .invalid("The response does not match JSON v1. In Use ChatGPT, choose Output: Text, turn off Follow Up, and use the setup prompt. Markdown and quoted numbers are not accepted.")
    }

    private static func validText(_ value: String, max: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.count <= max
    }

    /// Missing means an older response, never an estimate of zero grams.
    static func validateFiber(_ value: Double?) throws {
        guard let value else { return }
        guard value.isFinite, (0...1_500).contains(value) else {
            throw MealImportError.invalid("Fiber must be a nonnegative number up to 1500 g.")
        }
    }

    private static func validateFiberField(in dictionary: [String: Any]) throws {
        guard let raw = dictionary["fiber_g"] else { return }
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { throw shapeError }
        try validateFiber(number.doubleValue)
    }

    private static func sanitizeAdditionalNutrients(in dictionary: inout [String: Any]) {
        guard let raw = dictionary.removeValue(forKey: "additional_nutrients"),
              let fat = dictionary["fat_g"] as? Double, let carbs = dictionary["carbs_g"] as? Double else { return }
        dictionary["additional_nutrients"] = AdditionalNutrient.validated(raw, fat: fat, carbs: carbs,
                                                                         fiber: dictionary["fiber_g"] as? Double)
    }

    private static func object(_ value: Any, keys: Set<String>, optionalKeys: Set<String> = []) throws -> [String: Any] {
        guard let dictionary = value as? [String: Any],
              keys.isSubset(of: Set(dictionary.keys)),
              Set(dictionary.keys).isSubset(of: keys.union(optionalKeys)) else { throw shapeError }
        return dictionary
    }
}

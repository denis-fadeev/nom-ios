import SwiftUI
import UIKit

extension Text {
    func calorieDisplayStyle() -> Text {
        font(.tabularSystem(size: 64, weight: .medium, design: .rounded))
            .tracking(-1.6)
    }

    func nutritionSectionHeading(weight: Font.Weight = .regular) -> Text {
        font(.subheadline.weight(weight))
            .tracking(0.6)
    }
}

extension View {
    func nutritionMetricFont() -> some View {
        modifier(NutritionMetricFont())
    }
}

private struct NutritionMetricFont: ViewModifier {
    @ScaledMetric(relativeTo: .footnote) private var size = 14.0
    private static let weight = UIFont.Weight(rawValue: (UIFont.Weight.medium.rawValue + UIFont.Weight.semibold.rawValue) / 2)

    func body(content: Content) -> some View {
        content.font(.tabularSystem(size: size, weight: Self.weight))
    }
}

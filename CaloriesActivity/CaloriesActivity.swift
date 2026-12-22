import ActivityKit
import SwiftUI
import WidgetKit

@main
struct CaloriesActivityBundle: WidgetBundle {
    var body: some Widget {
        MealLiveActivity()
        MealCameraControl()
        MealLibraryControl()
        MealDictationControl()
        MealTextControl()
    }
}

struct MealLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MealActivityAttributes.self) { context in
            MealActivityContent(state: context.state, isStale: context.isStale,
                                includesHeader: true)
            .padding(.horizontal, 20).padding(.vertical, 16)
            .frame(minHeight: 84)
            .activityBackgroundTint(nil)
            .widgetURL(context.state.url(activityID: context.activityID))
            .transaction { $0.animation = nil }
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    MealActivityBrand()
                        .frame(height: 30)
                        .padding(.leading, 8).padding(.top, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    MealStepRing(state: context.state, isStale: context.isStale, size: 30, accent: .white)
                        .padding(.trailing, 8).padding(.top, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    MealActivityContent(state: context.state, isStale: context.isStale)
                        // Match the header's insets so both rows clear the mask.
                        .padding(.horizontal, 8).padding(.top, 4)
                        .transaction { $0.animation = nil }
                }
            } compactLeading: {
                Image(systemName: "fork.knife").resizable().scaledToFit()
                    .frame(width: 20, height: 22).foregroundStyle(.white)
                    .accessibilityLabel("Nom!")
            } compactTrailing: {
                MealStepRing(state: context.state, isStale: context.isStale, size: 22, accent: .white)
            } minimal: {
                MealStepRing(state: context.state, isStale: context.isStale, size: 22, accent: .white)
            }
            .contentMargins(.all, 16, for: .expanded)
            .widgetURL(context.state.url(activityID: context.activityID))
        }
    }
}

private struct MealActivityBrand: View {
    var color: Color = .white
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "fork.knife").resizable().scaledToFit()
                .frame(width: 12, height: 14)
                .accessibilityHidden(true)
            Text("CALORIES")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .accessibilityLabel("Nom!")
        }
        .foregroundStyle(color)
    }
}

/// Lock Screen groups the brand and title beside the ring. Dynamic Island
/// supplies its own leading/trailing header around the camera.
private struct MealActivityContent: View {
    let state: MealActivityAttributes.ContentState
    let isStale: Bool
    var includesHeader = false

    private var foreground: Color { includesHeader ? .primary : .white }
    private var delayed: Bool { isStale && state.isRunning }

    private var title: String {
        if delayed { return "Taking longer than expected" }
        var parts: [String] = []
        if state.nutrition?.isPastMeal == true { parts.append("Past meal") }
        if state.nutrition?.needsReview == true { parts.append("Review meal") }
        parts.append(state.title)
        return parts.joined(separator: " · ")
    }

    private var detail: String? {
        if delayed { return "Open Shortcuts to check the run." }
        return state.isRunning || state.nutrition != nil ? nil : state.detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: includesHeader ? 12 : 10) {
            if includesHeader {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        MealActivityBrand(color: foreground)
                        titleView
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    MealStepRing(state: state, isStale: isStale, size: 42, accent: foreground)
                        .fixedSize()
                }
                .frame(minHeight: 42)
            } else {
                titleView
            }
            if let nutrition = state.nutrition {
                MealEnergySummary(nutrition: nutrition, foreground: foreground,
                                  numberSize: includesHeader ? 48 : 36)
            } else if let detail {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(foreground)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(foreground)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .contentTransition(.identity)
    }

    private var titleView: some View {
        Text(title)
            .font(.system(size: 17, weight: .semibold))
            // Keep room for the calorie summary and bottom inset within the
            // system's 160-point Live Activity height budget.
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MealEnergySummary: View {
    let nutrition: MealActivityAttributes.ContentState.NutritionSummary
    let foreground: Color
    let numberSize: CGFloat

    private var added: String {
        nutrition.calories.hasSuffix(" added")
            ? String(nutrition.calories.dropLast(" added".count)) : nutrition.calories
    }

    private var balance: String {
        for suffix in [" left", " over"] {
            if nutrition.balance.hasSuffix(suffix) {
                let value = nutrition.balance.dropLast(suffix.count).replacingOccurrences(of: "-", with: "−")
                // Retained cards from earlier builds stored an unsigned over-target value.
                let sign = suffix == " over" && !value.hasPrefix("−") ? "−" : ""
                return "\(sign)\(value) kcal\(suffix)"
            }
        }
        return nutrition.balance
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(added)
                .font(.tabularSystem(size: numberSize, weight: .medium, design: .rounded))
                .accessibilityLabel(nutrition.calories)
            Text(balance)
                .font(.system(size: 13))
                .foregroundStyle(foreground)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Solid = complete, dotted = current, grey = waiting. No invented model percentage.
private struct MealStepRing: View {
    let state: MealActivityAttributes.ContentState
    let isStale: Bool
    let size: CGFloat
    let accent: Color
    private var lineWidth: CGFloat { size >= 30 ? 3 : 2 }
    private var delayed: Bool { isStale && state.isRunning }

    var body: some View {
        ZStack {
            ForEach(0..<3) { index in
                let from = CGFloat(index) / 3 + 0.022
                let to = CGFloat(index + 1) / 3 - 0.022
                if state.activeStep == index + 1 && !delayed {
                    // The active segment is dots only, with no grey track below.
                    Circle().trim(from: from, to: to)
                        .stroke(accent, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round,
                                                               dash: [0.5, lineWidth * 1.6]))
                        .rotationEffect(.degrees(-90))
                } else {
                    Circle().trim(from: from, to: to)
                        .stroke(index < state.completedSteps ? accent : accent.opacity(0.3),
                                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
            if state.succeeded {
                Image(systemName: "checkmark").font(.system(size: size * 0.33, weight: .bold)).foregroundStyle(accent)
            } else if delayed || !state.isRunning {
                Image(systemName: "exclamationmark").font(.system(size: size * 0.33, weight: .bold)).foregroundStyle(accent)
            }
        }
        .padding(lineWidth / 2)
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.succeeded ? "All three steps complete" :
                                "\(state.completedSteps) of 3 steps complete. \(delayed ? "Taking longer than expected" : state.title)")
    }
}

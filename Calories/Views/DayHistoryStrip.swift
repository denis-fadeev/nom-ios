import SwiftUI

struct DayHistoryStrip: View {
    let history: DayHistory
    let today: Date
    let targets: [DailyTargets]
    @Binding var selectedDate: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    private let calendar = Calendar.autoupdatingCurrent
    private var selectionAnimation: Animation? {
        reduceMotion || scenePhase != .active ? nil : .smooth(duration: 0.30)
    }

    private var todayStart: Date { DiaryDay.start(for: today, calendar: calendar) }
    private var selection: Date { DiaryDay.start(for: selectedDate ?? today, calendar: calendar) }
    private var days: [Date] {
        history.days(today: today, calendar: calendar)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    ForEach(days, id: \.self) { day in
                        HistoryDayCell(date: day, calories: history.caloriesByDay[day],
                                       target: DailyTargets.applicable(in: targets, on: day, calendar: calendar)?.calories ?? 2100,
                                       selected: day == selection, selectable: history.canSelect(day, today: today),
                                       future: day > todayStart) {
                            selectedDate = day == todayStart ? nil : day
                        }
                        .anchorPreference(key: SelectedDayBounds.self, value: .bounds) {
                            day == selection ? $0 : nil
                        }
                        .id(day)
                    }
                }
                .scrollTargetLayout().padding(.horizontal, 16)
            }
            .frame(height: 96).scrollIndicators(.hidden)
            // Keep the glass outside the scrolling viewport's mask so its edges can render.
            .backgroundPreferenceValue(SelectedDayBounds.self) { anchor in
                GeometryReader { geometry in
                    if let anchor {
                        let frame = geometry[anchor]
                        Color.clear
                            .frame(width: frame.width, height: frame.height)
                            .glassEffect(.regular, in: .rect(cornerRadius: 10))
                            .position(x: frame.midX, y: frame.midY)
                            .animation(selectionAnimation, value: selection)
                            .transition(.identity)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .contentShape(.rect)
            // A short press fails immediately on release, so day buttons do not
            // wait for a second tap. Movement cancels the hold to allow scrolling.
            .highPriorityGesture(LongPressGesture(minimumDuration: 0.5, maximumDistance: 10).onEnded { _ in
                withAnimation(selectionAnimation) {
                    selectedDate = nil
                    proxy.scrollTo(todayStart, anchor: .center)
                }
            })
            .accessibilityAction(named: "Go to Today") {
                selectedDate = nil
                proxy.scrollTo(todayStart, anchor: .center)
            }
            .onChange(of: selection) { _, day in
                // Let the glass start sliding before the strip centers the selected day.
                withAnimation(selectionAnimation?.delay(0.16)) {
                    proxy.scrollTo(day, anchor: .center)
                }
            }
            .onAppear { proxy.scrollTo(selection, anchor: .center) }
            .accessibilityIdentifier("dayHistory")
        }
    }

}

private struct SelectedDayBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

private struct HistoryDayCell: View {
    let date: Date
    let calories: Double?
    let target: Double
    let selected: Bool
    let selectable: Bool
    let future: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .caption) private var dateSize = 12.0
    private let trackHeight: CGFloat = 34
    private var labelOpacity: Double { future ? 0.3 : (selectable ? 1 : 0.55) }
    private var ratio: Double { max(0, (calories ?? 0) / max(target, 1)) }
    private var barHeight: CGFloat { calories.map { $0 > 0 ? min(trackHeight, max(2, trackHeight * ratio)) : 0 } ?? 0 }
    private var goalHeight: CGFloat { barHeight / max(ratio, 1) }
    private var isOverTarget: Bool { ratio > 1 }
    private var label: String {
        let style = Calendar.autoupdatingCurrent.component(.day, from: date) == 1
            ? Date.FormatStyle.dateTime.month(.abbreviated)
            : Date.FormatStyle.dateTime.weekday(.narrow)
        return date.formatted(style.locale(AppFormat.locale))
    }

    var body: some View {
        let trackShape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        let dayColor = colorScheme == .dark ? Color.white : Color.black
        let outlineOpacity = barHeight > 0 ? 0.60 : 0.22
        Button(action: action) {
            VStack(spacing: 5) {
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(dayColor)
                    .opacity(labelOpacity)
                ZStack(alignment: .bottom) {
                    if barHeight > 0 {
                        VStack(spacing: 0) {
                            if isOverTarget {
                                Rectangle().fill(.red)
                                    .frame(height: barHeight - goalHeight)
                            }
                            Rectangle().fill(Color.primary)
                                .frame(height: goalHeight)
                        }
                        .frame(width: 18)
                    }
                }
                .frame(width: 18, height: trackHeight, alignment: .bottom)
                // A single clip keeps short fills flush with the track's lower corners.
                .clipShape(trackShape)
                .background {
                    trackShape.strokeBorder(dayColor.opacity(outlineOpacity), lineWidth: 1 / displayScale)
                }
                .frame(width: 24)
                Text(date, format: .dateTime.day())
                    .font(.tabularSystem(size: dateSize, weight: selected ? .bold : .medium))
                    .opacity(labelOpacity)
            }
            .frame(width: 34, height: 82)
            .contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(!selectable)
        .accessibilityIdentifier(DayHistory.dayID(date))
        .accessibilityLabel(date.formatted(.dateTime.weekday(.wide).month(.wide).day().year().locale(AppFormat.locale)))
        .accessibilityValue(calories.map { "\(Int($0.rounded())) of \(Int(target.rounded())) kcal, \(Int((ratio * 100).rounded())) percent of target\(isOverTarget ? ", over target" : "")\(selected ? ", selected" : "")" } ?? (future ? "Future date" : "No meals"))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

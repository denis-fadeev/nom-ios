import Foundation

enum AppFormat {
    static let locale = Locale(identifier: "en_US")

    /// Keep the interface in English while following the system's clock format.
    static var interfaceLocale: Locale {
        var components = Locale.Components(locale: locale)
        components.hourCycle = Locale.autoupdatingCurrent.hourCycle
        return Locale(components: components)
    }
}

/// Diary dates use local 04:00 boundaries; stored meal timestamps stay unchanged.
enum DiaryDay {
    static func start(for date: Date, calendar: Calendar = .autoupdatingCurrent) -> Date {
        let boundary = calendar.date(bySettingHour: 4, minute: 0, second: 0, of: date)!
        guard date < boundary else { return boundary }
        let previous = calendar.date(byAdding: .day, value: -1, to: date)!
        return calendar.date(bySettingHour: 4, minute: 0, second: 0, of: previous)!
    }

    static func interval(containing date: Date, calendar: Calendar = .autoupdatingCurrent) -> DateInterval {
        let start = start(for: date, calendar: calendar)
        let next = calendar.date(byAdding: .day, value: 1, to: start)!
        let end = calendar.date(bySettingHour: 4, minute: 0, second: 0, of: next)!
        return DateInterval(start: start, end: end)
    }

    static func contains(_ date: Date, inDayOf other: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        start(for: date, calendar: calendar) == start(for: other, calendar: calendar)
    }
}

struct DayHistory: Sendable {
    let caloriesByDay: [Date: Double]

    init(_ entries: [(date: Date, calories: Double)], calendar: Calendar = .autoupdatingCurrent) {
        var totals: [Date: Double] = [:]
        for entry in entries {
            totals[DiaryDay.start(for: entry.date, calendar: calendar), default: 0] += entry.calories
        }
        caloriesByDay = totals
    }

    func canSelect(_ date: Date, today: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        let day = DiaryDay.start(for: date, calendar: calendar)
        let current = DiaryDay.start(for: today, calendar: calendar)
        return day <= current && (day == current || caloriesByDay[day] != nil)
    }

    /// Keep the real history, with just enough empty dates to center its endpoints.
    func days(today: Date, calendar: Calendar = .autoupdatingCurrent) -> [Date] {
        let current = DiaryDay.start(for: today, calendar: calendar)
        let first = caloriesByDay.keys.filter { $0 <= current }.min() ?? current
        let historyLength = calendar.dateComponents([.day], from: first, to: current).day ?? 0
        return (-(historyLength + 5)...5).compactMap {
            calendar.date(byAdding: .day, value: $0, to: current)
        }
    }

    static func dayID(_ date: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: DiaryDay.start(for: date, calendar: calendar))
        return String(format: "day-%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

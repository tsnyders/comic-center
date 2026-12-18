import Foundation

/// Rows of one calendar day, for History and Updates.
public struct DaySection<Item> {
    /// The start of the day.
    public var day: Date
    public var items: [Item]

    public init(day: Date, items: [Item]) {
        self.day = day
        self.items = items
    }
}

extension DaySection: Sendable where Item: Sendable {}
extension DaySection: Equatable where Item: Equatable {}
extension DaySection: Hashable where Item: Hashable {}
extension DaySection: Identifiable {
    public var id: Date { day }
}

extension DaySection {
    /// Splits rows already sorted newest first into days, keeping their order.
    public static func byDay(_ items: [Item], calendar: Calendar = .current, date: (Item) -> Date?) -> [DaySection] {
        var sections: [DaySection] = []
        for item in items {
            let day = calendar.startOfDay(for: date(item) ?? .distantPast)
            if sections.last?.day == day {
                sections[sections.count - 1].items.append(item)
            } else {
                sections.append(DaySection(day: day, items: [item]))
            }
        }
        return sections
    }

    /// "Today", "Yesterday", else the date: "Monday 14 December", with the year when it is not this one.
    public static func title(for day: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        var style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).weekday(.wide).day().month(.wide)
        if calendar.component(.year, from: day) != calendar.component(.year, from: now) { style = style.year() }
        return day.formatted(style)
    }
}

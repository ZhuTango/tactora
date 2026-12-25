import Foundation

struct Countdown: Codable, Identifiable, Equatable {
    enum Mode: String, Codable { case once, yearly, since }
    var id = UUID()
    var name = ""
    var mode = Mode.once
    var lunar = false
    // Store a civil date so travel never shifts the selected day.
    var components: DateComponents

    static var solar: Calendar { Calendar(identifier: .gregorian) }
    static var chinese: Calendar { Calendar(identifier: .chinese) }
    init(date: Date) {
        components = Self.solar.dateComponents([.year, .month, .day], from: date)
    }
    var date: Date {
        get { Self.solar.date(from: components)! }
        set { components = Self.solar.dateComponents([.year, .month, .day], from: newValue) }
    }

    // July always belongs to the lunar year that started in this Gregorian year.
    static func months(in year: Int) -> [Date] {
        let july = solar.date(from: DateComponents(year: year, month: 7, day: 1))!
        let interval = chinese.dateInterval(of: .year, for: july)!
        var result = [Date]()
        var cursor = interval.start
        while cursor < interval.end {
            result.append(cursor)
            cursor = chinese.dateInterval(of: .month, for: cursor)!.end
        }
        return result
    }

    func matches(_ day: Date) -> Bool {
        let start = date
        guard mode == .yearly else { return Self.solar.isDate(day, inSameDayAs: start) }
        guard day >= start else { return false }
        let calendar = lunar ? Self.chinese : Self.solar
        return calendar.dateComponents([.month, .day], from: day)
            == calendar.dateComponents([.month, .day], from: start)
    }

    func target(from today: Date) -> Date? {
        let start = date
        let now = Self.solar.startOfDay(for: today)
        guard mode == .yearly, start < now else { return start }
        let cal = lunar ? Self.chinese : Self.solar
        var parts = cal.dateComponents([.month, .day], from: start)
        var year = cal.dateInterval(of: .year, for: now)!.start
        // Foundation normalizes missing leap months and invalid days. Verify the
        // round trip so Feb 29 and lunar birthdays never drift into another month.
        for _ in 0..<200 {
            parts.era = cal.component(.era, from: year)
            parts.year = cal.component(.year, from: year)
            if let candidate = cal.date(from: parts), candidate >= now, matches(candidate) {
                return candidate
            }
            year = cal.dateInterval(of: .year, for: year)!.end
        }
        return nil
    }

    static func days(to date: Date, from today: Date) -> Int {
        solar.dateComponents([.day], from: solar.startOfDay(for: today), to: solar.startOfDay(for: date)).day!
    }
}

struct CountdownList: Codable {
    var items: [Countdown] = []
    var pinnedID: UUID?
    var pinned: Countdown? { items.first { $0.id == pinnedID } }

    mutating func save(_ item: Countdown, pinned: Bool) {
        if let i = items.firstIndex(where: { $0.id == item.id }) { items[i] = item }
        else { items.append(item) }
        if pinned { pinnedID = item.id }
        else if pinnedID == item.id { pinnedID = nil }
    }

    mutating func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        if pinnedID == id { pinnedID = nil }
    }
}

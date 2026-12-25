import Foundation

struct Countdown: Codable, Identifiable, Equatable {
    enum Mode: String, Codable { case once, yearly, since }
    var id = UUID()
    var name = ""
    var mode = Mode.once
    var lunar = false
    // Keep the persisted mode and target readable by earlier versions.
    enum Kind { case once, yearly, since, birthday, milestone }
    var birthday: Bool?
    var milestoneDays: Int?
    var theme: String?
    var icon: String?
    var photo: Data?

    var kind: Kind {
        get {
            switch mode {
            case .once: return milestoneDays == nil ? .once : .milestone
            case .since: return .since
            case .yearly: return (birthday ?? (name.contains("生日") || name.localizedCaseInsensitiveContains("birthday"))) ? .birthday : .yearly
            }
        }
        set {
            let origin = startDate
            birthday = newValue == .birthday
            mode = newValue == .since ? .since : (newValue == .yearly || newValue == .birthday ? .yearly : .once)
            milestoneDays = newValue == .milestone ? (milestoneDays ?? 1000) : nil
            startDate = origin
        }
    }

    var startDate: Date {
        get { Self.solar.date(byAdding: .day, value: -(milestoneDays ?? 0), to: date) ?? date }
        set { date = Self.solar.date(byAdding: .day, value: milestoneDays ?? 0, to: newValue) ?? newValue }
    }

    mutating func setMilestone(_ days: Int) {
        guard (1...99999).contains(days) else { return }
        let origin = startDate
        kind = .milestone
        milestoneDays = days
        startDate = origin
    }

    func nextThousand(from today: Date) -> Int {
        let elapsed = Self.days(to: today, from: startDate)
        return max(1, (elapsed + 999) / 1000) * 1000
    }

    func age(at target: Date) -> Int? {
        guard kind == .birthday else { return nil }
        let cal = lunar ? Self.chinese : Self.solar
        guard let birth = cal.dateInterval(of: .year, for: date)?.start,
              let year = cal.dateInterval(of: .year, for: target)?.start else { return nil }
        return cal.dateComponents([.year], from: birth, to: year).year
    }
    // Missing in existing records. An explicit empty set disables all reminders.
    var reminderDays: Set<Int>?
    static let offsets = [5, 1, 0]
    var enabledDays: Set<Int> {
        get { reminderDays ?? Set(Self.offsets) }
        set { reminderDays = newValue }
    }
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

struct CountdownReminder: Identifiable, Equatable {
    let id: String
    let name: String
    let days: Int

    static func due(_ items: [Countdown], at now: Date, excluding dismissed: Set<String>) -> [Self] {
        let cal = Countdown.solar
        guard cal.component(.hour, from: now) >= 9 else { return [] }
        return items.compactMap { item in
            guard !item.enabledDays.isEmpty else { return nil }
            var event = item
            // Days-since cards retain the original start date for display.
            if event.mode == .since { event.mode = .yearly }
            guard let date = event.target(from: now) else { return nil }
            let days = Countdown.days(to: date, from: now)
            guard Countdown.offsets.contains(days), item.enabledDays.contains(days) else { return nil }
            let parts = cal.dateComponents([.year, .month, .day], from: date)
            let key = "\(item.id)-\(parts.year!)-\(parts.month!)-\(parts.day!)-\(days)"
            guard !dismissed.contains(key) else { return nil }
            return Self(id: key, name: item.name, days: days)
        }.sorted { $0.days < $1.days }
    }
}

struct CountdownList: Codable {
    var items: [Countdown] = []
    var rotationIDs: Set<UUID>?
    var rotationSeconds: Int?
    var rotating: Bool { (rotationSeconds ?? 0) > 0 && (rotationIDs?.count ?? 0) > 1 }

    func menuItems(at today: Date) -> [Countdown] {
        guard rotating, let ids = rotationIDs else { return [pinned].compactMap { $0 } }
        return items.filter { ids.contains($0.id) }.compactMap { item -> (Countdown, Int)? in
            guard let date = item.target(from: today) else { return nil }
            let days = Countdown.days(to: date, from: today)
            return (item, days >= 0 ? days : Int.max)
        }.sorted { $0.1 < $1.1 }.map { $0.0 }
    }

    var pinnedID: UUID?
    var pinned: Countdown? { items.first { $0.id == pinnedID } }

    mutating func save(_ item: Countdown, pinned: Bool) {
        if let i = items.firstIndex(where: { $0.id == item.id }) { items[i] = item }
        else { items.append(item) }
        if pinned { pinnedID = item.id }
        else if pinnedID == item.id { pinnedID = nil }
    }

    enum Order { case nearest, date, name }

    mutating func sort(by order: Order, today: Date) {
        if order == .name {
            items.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return
        }
        // Resolve recurring dates once per item and keep ties in the user's order.
        items = items.map { item -> (Countdown, Int) in
            guard let target = item.target(from: today) else { return (item, Int.max) }
            let days = Countdown.days(to: target, from: today)
            return (item, order == .nearest ? abs(days) : days)
        }.sorted { $0.1 < $1.1 }.map { $0.0 }
    }

    mutating func move(_ id: UUID, step: Int) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items.indices.contains(index + step) else { return }
        items.insert(items.remove(at: index), at: index + step)
    }

    mutating func move(_ id: UUID, onto target: UUID) {
        guard id != target, let index = items.firstIndex(where: { $0.id == id }),
              let destination = items.firstIndex(where: { $0.id == target }) else { return }
        items.insert(items.remove(at: index), at: destination)
    }

    mutating func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        rotationIDs?.remove(id)
        if (rotationIDs?.count ?? 0) < 2 { rotationSeconds = nil }
        if pinnedID == id { pinnedID = nil }
    }
}

/// Months are represented by their first civil day, so leap months have distinct identities.
struct CountdownMonth {
    let calendar: Calendar
    let start: Date
    let year: Int
    let days: [Date]
    private let end: Date
    let lunar: Bool

    init(_ date: Date, lunar: Bool) {
        let cal = lunar ? Countdown.chinese : Countdown.solar
        let interval = cal.dateInterval(of: .month, for: date)!
        let month = interval.start
        end = interval.end
        let offset = (cal.component(.weekday, from: month) + 5) % 7
        self.lunar = lunar
        calendar = cal
        start = month
        year = Countdown.solar.component(.year, from: cal.dateInterval(of: .year, for: month)!.start)
        days = (0..<42).map { cal.date(byAdding: .day, value: $0 - offset, to: month)! }
    }

    func contains(_ date: Date) -> Bool {
        date >= start && date < end
    }

    func months(_ year: Int) -> [Date] {
        if lunar { return Countdown.months(in: year) }
        return (1...12).map { calendar.date(from: DateComponents(year: year, month: $0, day: 1))! }
    }

    func adjacent(_ delta: Int) -> Date {
        if delta < 0 { return calendar.date(byAdding: .day, value: -1, to: start)! }
        return end
    }
}

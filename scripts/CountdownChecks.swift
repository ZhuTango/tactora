import Foundation

@main struct CountdownChecks {
    static func main() throws {
        func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
            Countdown.solar.date(from: DateComponents(year: y, month: m, day: d))!
        }
        let today = date(2026, 12, 24)
        precondition(Countdown.days(to: date(2026, 3, 9), from: date(2026, 3, 8)) == 1)
        precondition(Countdown.days(to: date(2026, 11, 2), from: date(2026, 11, 1)) == 1)
        precondition(Countdown.days(to: today, from: today.addingTimeInterval(86399)) == 0)
        var goal = Countdown(date: date(2026, 12, 25))
        goal.setMilestone(10000)
        precondition(goal.kind == .milestone && goal.date == date(2054, 5, 12))
        precondition(goal.matches(date(2054, 5, 12)) && !goal.matches(goal.startDate))
        precondition(goal.startDate == date(2026, 12, 25))
        goal.setMilestone(5000)
        goal.startDate = date(2020, 9, 14)
        precondition(goal.nextThousand(from: today) == 3000 && goal.nextThousand(from: goal.date) == 5000)
        precondition(Countdown.days(to: goal.date, from: goal.startDate) == 5000)
        goal.kind = .since
        precondition(goal.date == date(2020, 9, 14) && goal.milestoneDays == nil)
        var ageSample = Countdown(date: date(2000, 2, 29))
        ageSample.mode = .yearly
        ageSample.name = "生日"
        precondition(ageSample.kind == .birthday && ageSample.age(at: ageSample.target(from: today)!) == 28)
        ageSample.kind = .yearly
        precondition(ageSample.age(at: today) == nil)
        ageSample.kind = .birthday
        ageSample.date = date(1990, 3, 2)
        ageSample.lunar = true
        precondition(ageSample.age(at: ageSample.target(from: today)!) == 37)
        ageSample.date = date(1950, 5, 3)
        precondition(ageSample.age(at: ageSample.target(from: today)!) == 77)
        let past = Countdown(date: date(2026, 1, 1))
        precondition(past.target(from: today) == past.date && !past.matches(date(2027, 1, 1)))
        var spring = Countdown(date: date(2026, 2, 17))
        spring.mode = .yearly
        spring.lunar = true
        let next = date(2027, 2, 6)
        precondition(spring.target(from: today) == next)
        precondition(Countdown.days(to: next, from: today) == 44)
        precondition(spring.target(from: next.addingTimeInterval(3600)) == next)
        precondition(spring.target(from: date(2027, 2, 7)) == date(2028, 1, 26))
        func reminders(_ item: Countdown, _ day: Date, hour: Int = 9, excluding: Set<String> = []) -> [CountdownReminder] {
            let now = Countdown.solar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
            return CountdownReminder.due([item], at: now, excluding: excluding)
        }
        let legacy = try JSONDecoder().decode(Countdown.self, from: JSONEncoder().encode(spring))
        precondition(legacy.enabledDays == [0, 1, 5])
        precondition(reminders(legacy, date(2027, 2, 1), hour: 8).isEmpty)
        let five = reminders(legacy, date(2027, 2, 1))
        precondition(five.map(\.days) == [5])
        let dismissed = Set(five.map(\.id))
        precondition(reminders(legacy, date(2027, 2, 1), hour: 20, excluding: dismissed).isEmpty)
        precondition(reminders(legacy, date(2027, 2, 4)).isEmpty)
        precondition(reminders(legacy, date(2027, 2, 5), excluding: dismissed).map(\.days) == [1])
        precondition(reminders(legacy, next, hour: 22).map(\.days) == [0])
        precondition(reminders(legacy, date(2027, 2, 7)).isEmpty)
        var anniversary = past
        precondition(reminders(past, date(2026, 12, 27)).isEmpty)
        anniversary.mode = .since
        precondition(reminders(anniversary, date(2026, 12, 27)).map(\.days) == [5])
        precondition(anniversary.target(from: today) == past.date)
        anniversary.enabledDays = [0]
        precondition(reminders(anniversary, date(2026, 12, 31)).isEmpty)
        precondition(reminders(anniversary, date(2027, 1, 1)).map(\.days) == [0])
        anniversary.enabledDays = []
        let muted = try JSONDecoder().decode(Countdown.self, from: JSONEncoder().encode(anniversary))
        precondition(reminders(muted, date(2027, 1, 1)).isEmpty)
        var lunarSince = spring
        lunarSince.mode = .since
        precondition(reminders(lunarSince, next).map(\.days) == [0])
        precondition(reminders(Countdown(date: date(2026, 3, 10)), date(2026, 3, 5)).map(\.days) == [5])
        print("PASS: reminder offsets, local 09:00, catch-up, dismissal, lunar anniversaries and muted dates")
        let leap = date(2025, 7, 25)
        precondition(Countdown.months(in: 2025).count == 13 && Countdown.months(in: 2025).contains(leap))
        let june = CountdownMonth(leap, lunar: true)
        precondition(june.start == leap && june.months(2025)[6] == leap)
        precondition(!june.contains(date(2025, 7, 24)))
        precondition(june.days.filter(june.contains).count == 29)
        precondition(june.adjacent(-1) == date(2025, 7, 24))
        precondition(june.adjacent(1) == date(2025, 8, 23))
        let may = CountdownMonth(date(2027, 5, 15), lunar: false)
        precondition(may.days[35] == date(2027, 5, 31))
        precondition(may.days.filter(may.contains).count == 31)
        precondition(CountdownMonth(today, lunar: false).adjacent(1) == date(2027, 1, 1))
        precondition(CountdownMonth(date(2027, 2, 5), lunar: true).year == 2026)
        var birthday = Countdown(date: leap)
        birthday.lunar = true
        birthday.mode = .yearly
        precondition(!birthday.matches(date(2026, 7, 14)))
        let future = birthday.target(from: today)!
        precondition(LunarDate(future).fullLabel == "闰六月初一")
        var feb = Countdown(date: date(2024, 2, 29))
        feb.mode = .yearly
        precondition(feb.target(from: today) == date(2028, 2, 29))
        feb.mode = .since
        precondition(feb.target(from: today) == feb.date)
        precondition(Countdown.days(to: date(2020, 9, 14), from: today) == -2292)
        var list = CountdownList()
        list.save(spring, pinned: true)
        list.save(feb, pinned: true)
        list = try JSONDecoder().decode(CountdownList.self, from: JSONEncoder().encode(list))
        precondition(list.pinned == feb && list.items.count == 2)
        list.move(feb.id, step: -1)
        list.move(feb.id, step: -1)
        precondition(list.items == [feb, spring] && list.pinned == feb)
        feb.name = "B"
        spring.name = "A"
        list.save(feb, pinned: true)
        list.save(spring, pinned: false)
        precondition(list.items.first == feb)
        list.sort(by: .nearest, today: today)
        precondition(list.items == [spring, feb])
        list.sort(by: .date, today: today)
        precondition(list.items == [feb, spring])
        list.sort(by: .name, today: today)
        precondition(list.items == [spring, feb] && list.pinned == feb)
        list.save(past, pinned: false)
        list.move(spring.id, onto: past.id)
        precondition(list.items == [feb, past, spring])
        list.move(spring.id, onto: feb.id)
        list.move(feb.id, onto: feb.id)
        list.move(past.id, onto: UUID())
        precondition(list.items == [spring, feb, past] && list.pinned == feb)
        list.remove(past.id)
        list.remove(feb.id)
        precondition(list.pinned == nil && list.items == [spring])
        var carousel = CountdownList(items: [goal, spring, ageSample], pinnedID: goal.id)
        carousel.rotationIDs = [goal.id, spring.id, ageSample.id]
        carousel.rotationSeconds = 15
        precondition(carousel.menuItems(at: today) == [spring, ageSample, goal])
        carousel.remove(spring.id)
        carousel.remove(ageSample.id)
        precondition(!carousel.rotating && carousel.menuItems(at: today) == [goal])
        print("PASS: milestone calculation, leap birthday, lunar age across cycles and rotation order")
        print("PASS: lunar years, leap months, leap days, elapsed days and pin persistence")
    }
}

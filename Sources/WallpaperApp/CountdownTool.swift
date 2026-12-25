import SwiftUI
import AppKit

@MainActor private func tr(_ zh: String, _ en: String) -> String { AppLanguage.english ? en : zh }

@MainActor private var countdownLocale: Locale { Locale(identifier: tr("zh_CN", "en_US")) }

@MainActor
final class CountdownTool: NSObject, ObservableObject, NSPopoverDelegate {
    let button = StatusSegment()
    private let popover = NSPopover()
    private let defaults: UserDefaults
    private static let key = "countdown.list.v1"
    @Published private(set) var today = Date()
    @Published private(set) var list: CountdownList
    private var observers: [Any] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        list = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(CountdownList.self, from: $0) } ?? CountdownList()
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        button.click = { [weak self] in self?.toggle() }
    }

    func change(_ edit: (inout CountdownList) -> Void) {
        var updated = list
        edit(&updated)
        guard let data = try? JSONEncoder().encode(updated) else { return }
        defaults.set(data, forKey: Self.key)
        list = updated
        update()
    }

    func stop() {
        close()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        button.segmentWidth = 0
    }

    func refresh() {
        stop()
        guard ToolFeature.countdown.isEnabled(in: defaults) else { return }
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.update() }
            })
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(update), name: NSWorkspace.didWakeNotification, object: nil)
        update()
    }

    @objc private func update() {
        guard ToolFeature.countdown.isEnabled(in: defaults) else { return }
        today = Date()
        guard let item = list.pinned, let target = item.target(from: today) else {
            button.image = NSImage(systemSymbolName: "hourglass", accessibilityDescription: nil)
            button.toolTip = tr("倒计时与纪念日", "Countdowns & anniversaries")
            button.segmentWidth = 28
            return
        }
        let days = Countdown.days(to: target, from: today)
        let value = days == 0 ? tr("今天", "Today") : (days < 0 ? "+" : "−") + String(abs(days)) + tr("天", "d")
        let name = item.name.count > 6 ? String(item.name.prefix(6)) + "…" : item.name
        button.image = nil
        button.attributedTitle = NSAttributedString(string: name + " " + value, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.black
        ])
        button.toolTip = item.name + " · " + value
        button.segmentWidth = ceil(button.attributedTitle.size().width) + 12
    }

    func settingsView() -> NSView { NSHostingView(rootView: CountdownBoard(tool: self)) }
    func close() { if popover.isShown { popover.close() } }
    func toggle() {
        if popover.isShown { close(); return }
        guard let host = button.host, !button.isHidden else { return }
        update()
        // Establish the final size before AppKit positions the popover below the menu bar.
        let size = NSSize(width: 544, height: 464)
        let controller = NSHostingController(rootView: CountdownBoard(tool: self).frame(width: size.width, height: size.height))
        controller.sizingOptions = []
        controller.preferredContentSize = size
        popover.contentViewController = controller
        popover.contentSize = size
        popover.show(relativeTo: button.frame, of: host, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }
    func popoverWillShow(_ notification: Notification) { button.expanded = true }
    func popoverDidClose(_ notification: Notification) {
        button.expanded = false
        popover.contentViewController = nil
    }
}

@MainActor
struct CountdownBoard: View {
    @ObservedObject var tool: CountdownTool
    @State private var editing: Countdown?
    @State private var selected: Date?
    private var cal: Calendar { Countdown.solar }

    init(tool: CountdownTool, selected: Date? = nil, editing: Countdown? = nil) {
        self.tool = tool
        _selected = State(initialValue: selected)
        _editing = State(initialValue: editing)
    }

    var body: some View {
        Group {
            if let editing {
                CountdownEditor(tool: tool, draft: editing) { self.editing = nil }
            } else {
                VStack(spacing: 16) {
                    HStack(spacing: 12) {
                        Text(tr("倒计时与纪念日", "Countdowns")).font(.title2.bold())
                        Spacer()
                        Picker("", selection: Binding(get: { selected != nil }, set: { selected = $0 ? tool.today : nil })) {
                            Text(tr("全部", "All")).tag(false)
                            Text(tr("月历", "Month")).tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 132)
                        Button { editing = Countdown(date: selected ?? tool.today) } label: {
                            Label(tr("添加", "Add"), systemImage: "plus")
                        }.buttonStyle(.borderedProminent)
                    }
                    if let selected { monthView(selected) }
                    else if tool.list.items.isEmpty {
                        Spacer()
                        Image(systemName: "hourglass").font(.system(size: 42)).foregroundStyle(.tint)
                        Text(tr("下一个值得期待的日子", "Your next special day")).font(.headline)
                        Text(tr("记下生日、节日或相伴的第一天", "Save a birthday, holiday or anniversary.")).foregroundStyle(.secondary)
                        Button(tr("添加日期", "Add a date")) { editing = Countdown(date: tool.today) }
                        Spacer()
                    } else {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 12)], spacing: 12) {
                                ForEach(tool.list.items) { item in card(item) }
                            }
                        }
                    }
                }
            }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.locale, countdownLocale)
    }

    private func card(_ item: Countdown) -> some View {
        let target = item.target(from: tool.today)
        let days = target.map { Countdown.days(to: $0, from: tool.today) }
        let pinned = tool.list.pinnedID == item.id
        let color: Color = item.mode == .since ? .purple : item.lunar ? .orange : .blue
        return ZStack(alignment: .top) {
            Button { selected = target ?? item.date } label: {
                VStack(spacing: 6) {
                    Text(item.name).font(.headline).lineLimit(1).padding(.horizontal, 32)
                    if let days, let target {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            if days != 0 { Text(days > 0 ? tr("还有", "In") : tr("已过", "Past")).font(.caption) }
                            Text(days == 0 ? tr("今天", "Today") : String(abs(days)))
                                .font(.system(size: 38, weight: .semibold, design: .rounded)).foregroundStyle(color)
                            if days != 0 { Text(tr("天", abs(days) == 1 ? "day" : "days")).font(.caption) }
                        }
                        Text((item.lunar ? LunarDate(target).fullLabel + " · " : "") + target.formatted(Date.FormatStyle(date: .numeric, time: .omitted, locale: countdownLocale)))
                            .font(.caption).foregroundStyle(.secondary)
                    } else { Text(tr("暂无匹配日期", "No matching date")) }
                }.frame(maxWidth: .infinity).frame(height: 136)
                .background(LinearGradient(colors: [color.opacity(0.18), color.opacity(0.05)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 15))
                .contentShape(Rectangle())
            }.help(tr("在月历中查看", "Show in month"))
            HStack {
                Button { tool.change { $0.pinnedID = pinned ? nil : item.id } } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin").foregroundStyle(pinned ? color : .secondary)
                }.help(pinned ? tr("取消固定", "Unpin") : tr("固定到菜单栏", "Pin to menu bar"))
                Spacer()
                Button { editing = item } label: { Image(systemName: "pencil") }.help(tr("编辑", "Edit"))
            }.padding(12)
        }.buttonStyle(.plain)
    }

    private func monthView(_ date: Date) -> some View {
        let model = CalendarMonth(containing: date)
        let events = tool.list.items.filter { $0.matches(date) }
        return VStack(spacing: 6) {
            HStack {
                Text(date.formatted(.dateTime.year().month(.wide).locale(countdownLocale))).font(.headline)
                Spacer()
                Button { selected = model.moving(months: -1) } label: { Image(systemName: "chevron.left") }
                Button(tr("今天", "Today")) { selected = tool.today }
                Button { selected = model.moving(months: 1) } label: { Image(systemName: "chevron.right") }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 2) {
                ForEach(tr("一 二 三 四 五 六 日", "Mon Tue Wed Thu Fri Sat Sun").split(separator: " "), id: \.self) { Text(String($0)).foregroundStyle(.secondary) }
                ForEach(Array(model.days.dropFirst(7).dropLast(7)), id: \.self) { day in
                    let chosen = cal.isDate(day, inSameDayAs: date)
                    let marked = tool.list.items.contains { $0.matches(day) }
                    Button { selected = day } label: {
                        VStack(spacing: 0) {
                            Text(String(cal.component(.day, from: day))).bold()
                            Text(LunarDate(day).shortLabel).font(.system(size: 10))
                            Circle().fill(chosen ? Color.white : .orange).frame(width: 4, height: 4).opacity(marked ? 1 : 0)
                        }.frame(maxWidth: .infinity).frame(height: 37)
                        .foregroundStyle(chosen ? Color.white : model.contains(day) ? .primary : .secondary)
                        .background(chosen ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            Divider()
            HStack {
                Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: countdownLocale)) + " · " + LunarDate(date).fullLabel).font(.callout)
                Spacer()
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(events) { item in Button(item.name) { editing = item } }
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

@MainActor
private struct CountdownEditor: View {
    @ObservedObject var tool: CountdownTool
    @State var draft: Countdown
    let done: () -> Void
    @State private var pinned = false
    @State private var confirming = false
    @FocusState private var focused: Bool

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(label).font(.body.weight(.medium)).frame(width: 74, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }.frame(height: 46)
    }

    private func preview(_ name: String) -> some View {
        let next = draft.target(from: tool.today)
        let day = next ?? draft.date
        let date = day.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: countdownLocale))
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                Text(name.isEmpty ? tr("新的日子", "New event") : name)
                    .font(.system(size: 19, weight: .semibold)).lineLimit(1)
                Text((draft.mode == .yearly ? tr("下次 ", "Next ") : "") + date + "  ·  " + LunarDate(day).fullLabel).font(.callout).lineLimit(1).minimumScaleFactor(0.85)
            }.frame(maxWidth: 230, alignment: .leading)
            Spacer(minLength: 0)
            if let next {
                let days = Countdown.days(to: next, from: tool.today)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if days != 0 { Text(days > 0 ? tr("还有", "In") : tr("已过", "Past")) }
                    Text(days == 0 ? tr("今天", "Today") : String(abs(days)))
                        .font(.system(size: days == 0 ? 25 : 35, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    if days != 0 { Text(tr("天", abs(days) == 1 ? "day" : "days")) }
                }.fixedSize()
            } else { Text(tr("暂无匹配日期", "No match")) }
        }
        .foregroundStyle(.white).padding(.horizontal, 20).frame(height: 92)
        .background(CountdownLandscape(anniversary: draft.mode == .since))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        let existing = tool.list.items.contains { $0.id == draft.id }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 14) {
            Text(existing ? tr("编辑日期", "Edit date") : tr("添加日期", "Add date")).font(.title2.bold())
            preview(name)
            VStack(spacing: 0) {
                field(tr("名称", "Name")) {
                    TextField(tr("名称", "Name"), text: $draft.name, prompt: Text(tr("例如：春节、结婚纪念日", "Birthday, anniversary…")))
                        .textFieldStyle(.roundedBorder).focused($focused)
                }
                Divider()
                field(tr("类型", "Type")) {
                    Picker(tr("类型", "Type"), selection: $draft.mode) {
                        Text(tr("倒计时", "Countdown")).tag(Countdown.Mode.once)
                        Text(tr("每年重复", "Yearly")).tag(Countdown.Mode.yearly)
                        Text(tr("纪念日", "Days since")).tag(Countdown.Mode.since)
                    }.labelsHidden().pickerStyle(.segmented).help(hint)
                }
                Divider()
                field(tr("历法", "Calendar")) {
                    Picker(tr("历法", "Calendar"), selection: $draft.lunar) {
                        Text(tr("公历", "Gregorian")).tag(false)
                        Text(tr("农历", "Lunar")).tag(true)
                    }.labelsHidden().pickerStyle(.segmented)
                }
                Divider()
                field(tr("日期", "Date")) {
                    if draft.lunar { lunarPicker.labelsHidden() }
                    else {
                        DatePicker(tr("日期", "Date"), selection: $draft.date, in: dateRange, displayedComponents: .date)
                            .labelsHidden().environment(\.calendar, Countdown.solar)
                        Button(tr("今天", "Today")) { draft.date = tool.today }.buttonStyle(.link)
                    }
                }
                Divider()
                HStack {
                    Label(tr("固定到菜单栏", "Pin to menu bar"), systemImage: "pin")
                    Spacer()
                    if pinned, let previous = tool.list.pinned, previous.id != draft.id {
                        Text(tr("将替换「\(previous.name)」", "Replaces \(previous.name)")).lineLimit(1).foregroundStyle(.secondary)
                    }
                    Toggle(tr("固定到菜单栏", "Pin to menu bar"), isOn: $pinned).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }.frame(height: 46)
            }
            .padding(.horizontal, 16)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08)))
            HStack {
                if existing {
                    Button(tr("删除", "Delete"), role: .destructive) { confirming = true }
                        .alert(tr("删除「\(draft.name)」？", "Delete “\(draft.name)”?"), isPresented: $confirming) {
                            Button(tr("取消", "Cancel"), role: .cancel) {}
                            Button(tr("删除", "Delete"), role: .destructive) {
                                tool.change { $0.remove(draft.id) }
                                done()
                            }
                        }
                }
                Spacer()
                Button(tr("取消", "Cancel"), action: done).keyboardShortcut(.cancelAction)
                Button(tr("保存", "Save")) {
                    draft.name = name
                    tool.change { $0.save(draft, pinned: pinned) }
                    done()
                }.buttonStyle(.borderedProminent).disabled(name.isEmpty).keyboardShortcut(.defaultAction)
            }
        }.frame(maxWidth: 580).onAppear {
            pinned = tool.list.pinnedID == draft.id
            focused = true
        }
    }

    private var hint: String {
        switch draft.mode {
        case .once: return tr("到期后显示已过天数。", "Shows elapsed days after the date.")
        case .since: return tr("从所选日期累计天数，当天为第 0 天。", "Counts elapsed days from the original date, starting at zero.")
        case .yearly: return tr("从所选日期开始，每年按相同月日倒计时。没有对应日期或闰月的年份会跳过。", "Counts down to the same month and day each year. Missing dates and leap months are skipped.")
        }
    }

    private var dateRange: ClosedRange<Date> {
        let cal = Countdown.solar
        let first = cal.date(from: DateComponents(year: 1900, month: 1, day: 1))!
        let last = cal.date(from: DateComponents(year: 2100, month: 12, day: 31))!
        return min(first, draft.date)...max(last, draft.date)
    }

    private var lunarPicker: some View {
        let cal = Countdown.chinese
        let date = draft.date
        let year = Countdown.solar.component(.year, from: cal.dateInterval(of: .year, for: date)!.start)
        let months = Countdown.months(in: year)
        let month = cal.dateInterval(of: .month, for: date)!.start
        let day = cal.component(.day, from: date)
        func choose(_ start: Date, _ number: Int) {
            let count = cal.range(of: .day, in: .month, for: start)!.count
            draft.date = cal.date(byAdding: .day, value: min(count, number) - 1, to: start)!
        }
        return HStack {
            Picker(tr("年", "Year"), selection: Binding(get: { year }, set: { newYear in
                let options = Countdown.months(in: newYear)
                let same = options.filter { cal.component(.month, from: $0) == cal.component(.month, from: date) }
                choose(same.first { LunarDate($0).isLeapMonth == LunarDate(date).isLeapMonth } ?? same[0], day)
            })) {
                ForEach(min(1900, year)...max(2100, year), id: \.self) { Text(String($0)).tag($0) }
            }
            Picker(tr("月", "Month"), selection: Binding(get: { month }, set: { choose($0, day) })) {
                ForEach(months, id: \.self) { Text(LunarDate($0).monthName).tag($0) }
            }
            Picker(tr("日", "Day"), selection: Binding(get: { day }, set: { choose(month, $0) })) {
                ForEach(Array(cal.range(of: .day, in: .month, for: month)!), id: \.self) { number in
                    Text(LunarDate(cal.date(byAdding: .day, value: number - 1, to: month)!).dayName).tag(number)
                }
            }
        }
    }
}

// A decorative horizon keeps text on the darker sky at both edges.
private struct CountdownLandscape: View {
    let anniversary: Bool
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let sky = anniversary
                ? [Color(red: 0.32, green: 0.16, blue: 0.31), Color(red: 0.59, green: 0.29, blue: 0.35)]
                : [Color(red: 0.10, green: 0.17, blue: 0.34), Color(red: 0.23, green: 0.34, blue: 0.59)]
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(Gradient(colors: sky), startPoint: .zero, endPoint: CGPoint(x: w * 0.5, y: h)))
            let sun = CGPoint(x: w * 0.59, y: h * 0.57)
            let gold = Color(red: 1, green: 0.83, blue: 0.62)
            context.fill(Path(ellipseIn: CGRect(x: sun.x - 85, y: sun.y - 85, width: 170, height: 170)),
                         with: .radialGradient(Gradient(colors: [gold.opacity(0.52), .clear]), center: sun, startRadius: 0, endRadius: 85))
            context.fill(Path(ellipseIn: CGRect(x: sun.x - 14, y: sun.y - 14, width: 28, height: 28)), with: .color(gold))
            for i in 1...23 {
                let radius: CGFloat = i % 4 == 0 ? 1.8 : 1
                context.fill(Path(ellipseIn: CGRect(x: CGFloat(i * 73 % 97) / 97 * w, y: CGFloat(i * 13 % 33) + 4, width: radius, height: radius)), with: .color(.white.opacity(0.52)))
            }
            for layer in 0...2 {
                var ridge = Path()
                ridge.move(to: CGPoint(x: 0, y: h))
                for i in 0...80 {
                    let x = CGFloat(i) / 80
                    let wave = sin(x * 13 + CGFloat(layer) * 2) * 0.09 + cos(x * 36) * 0.035
                    ridge.addLine(to: CGPoint(x: x * w, y: h * (0.65 + CGFloat(layer) * 0.12 + wave)))
                }
                ridge.addLine(to: CGPoint(x: w, y: h))
                context.fill(ridge, with: .color(sky[0].opacity(0.44 + Double(layer) * 0.22)))
            }
        }.accessibilityHidden(true)
    }
}

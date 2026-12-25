import AppKit
import SwiftUI

@main struct CountdownUIChecks {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        precondition(CountdownLayout.height(count: 5, available: 900) == 516)
        precondition(CountdownLayout.height(count: 8, available: 900) == 664)
        precondition(CountdownLayout.height(count: 9, available: 900) == 664)
        precondition(CountdownLayout.height(count: 8, available: 620) == 620)
        let ids = (0..<5).map { _ in UUID() }
        let slots = Dictionary(uniqueKeysWithValues: ids.enumerated().map { i, id in
            (id, CGRect(x: (i % 2) * 112, y: (i / 2) * 112, width: 100, height: 100))
        })
        precondition(CountdownInsertion(ids: ids, source: nil, destination: ids[1]).vacancy == nil)
        let forward = CountdownInsertion(ids: ids, source: ids[0], destination: ids[3])
        precondition(forward.vacancy == ids[3])
        precondition(forward.shifted == [ids[1]: ids[0], ids[2]: ids[1], ids[3]: ids[2]])
        precondition(forward.offset(for: ids[2], frames: slots) == CGSize(width: 112, height: -112))
        let reverse = CountdownInsertion(ids: ids, source: ids[3], destination: ids[0])
        precondition(reverse.shifted == [ids[0]: ids[1], ids[1]: ids[2], ids[2]: ids[3]])
        precondition(CountdownInsertion(ids: ids, source: ids[2], destination: nil).shifted.isEmpty)
        func slot(_ x: Int, _ y: Int) -> UUID? {
            CountdownInsertion.slot(at: CGPoint(x: x, y: y), frames: slots, last: ids[4], columns: 2)
        }
        precondition(slot(105, 50) == ids[0] && slot(107, 50) == ids[1])
        precondition(slot(180, 280) == ids[4] && slot(240, 280) == nil)
        let key = "countdown.tests.\(UUID())"
        let defaults = UserDefaults(suiteName: key)!
        defer { defaults.removePersistentDomain(forName: key) }
        ToolFeature.calendar.setEnabled(false, in: defaults)
        let cal = Countdown.solar
        let morning = cal.startOfDay(for: Date())
        let tool = CountdownTool(defaults: defaults, now: { morning })
        tool.refresh()
        precondition(!tool.button.isHidden && tool.button.image != nil)
        for (title, year, month, day, mode, lunar) in [
            ("元旦", 2027, 1, 1, Countdown.Mode.yearly, false),
            ("春节", 2026, 2, 17, .yearly, true),
            ("结婚纪念日", 2020, 9, 14, .since, false),
            ("十五生日", 2024, 12, 15, .yearly, false)
        ] {
            var item = Countdown(date: cal.date(from: DateComponents(year: year, month: month, day: day))!)
            item.name = title
            item.mode = mode
            item.lunar = lunar
            tool.change { $0.save(item, pinned: lunar) }
        }
        precondition(tool.button.attributedTitle.string.hasPrefix("春节 "))
        let restored = CountdownTool(defaults: defaults)
        precondition(restored.list.pinned?.name == "春节")
        let pin = tool.list.pinnedID
        tool.change { $0.rotationIDs = Set($0.items.map(\.id)); $0.rotationSeconds = 5 }
        let width = tool.button.segmentWidth
        let first = tool.button.attributedTitle.string
        tool.rotate()
        precondition(tool.button.attributedTitle.string != first && width == tool.button.segmentWidth)
        precondition(CountdownTool(defaults: defaults).list.rotating)
        tool.change { $0.rotationSeconds = nil }
        precondition(tool.list.pinnedID == pin && tool.button.attributedTitle.string.hasPrefix("春节 "))
        var goal = Countdown(date: cal.date(from: DateComponents(year: 2026, month: 12, day: 25))!)
        goal.name = "旅行计划"
        goal.icon = "✈️"
        goal.theme = "ocean"
        goal.setMilestone(10000)
        let month = cal.date(from: DateComponents(year: 2027, month: 2, day: 6))!
        func picker(_ date: Date, _ lunar: Bool, _ page: CountdownDatePicker.Page = .days) -> NSView {
            NSHostingView(rootView: CountdownDatePicker(date: date, lunar: lunar, today: tool.today, page: page, cancel: {}, choose: { _, _ in })
                .padding(20).background(Color(nsColor: .windowBackgroundColor)))
        }
        let leap = cal.date(from: DateComponents(year: 2025, month: 7, day: 25))!
        for (name, view) in [
            ("countdown-today", picker(tool.today, false)),
            ("countdown-daylight", picker(month, false)),
            ("countdown-solar", picker(cal.date(from: DateComponents(year: 2027, month: 5, day: 21))!, false)),
            ("countdown-lunar", picker(leap, true)),
            ("countdown-years", picker(month, false, .years)),
            ("countdown-months", picker(leap, true, .months)),
            ("countdown", tool.settingsView()),
            ("countdown-goal", NSHostingView(rootView: CountdownBoard(tool: tool, editing: goal))),
            ("countdown-rotation", NSHostingView(rootView: CountdownRotation(tool: tool, close: {}).padding(20).background(Color(nsColor: .windowBackgroundColor)))),
            ("countdown-month", NSHostingView(rootView: CountdownBoard(tool: tool, selected: month))),
            ("countdown-settings", NSHostingView(rootView: CountdownBoard(tool: tool, editing: Countdown(date: tool.today)))),
            ("countdown-light", NSHostingView(rootView: CountdownBoard(tool: tool, editing: tool.list.items[2]))),
            ("countdown-editor", NSHostingView(rootView: CountdownBoard(tool: tool, editing: tool.list.pinned)))
        ] {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: name == "countdown-settings" ? 788 : 544, height: name == "countdown-settings" ? 590 : 464), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            window.appearance = NSAppearance(named: ["countdown-light", "countdown-months", "countdown-daylight"].contains(name) ? .aqua : .darkAqua)
            view.layoutSubtreeIfNeeded()
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/\(name).png"))
        }
        let photo = try CountdownTool.thumbnail(URL(fileURLWithPath: ".build/countdown-goal.png"))
        precondition(NSBitmapImageRep(data: photo)!.pixelsWide <= 600)
        goal.photo = photo
        let savedGoal = try JSONDecoder().decode(Countdown.self, from: JSONEncoder().encode(goal))
        precondition(savedGoal == goal)
        print("PASS: rotation, pin restore, thumbnail, milestone and style persistence")
        let pinned = tool.list.pinned!
        tool.change { $0.move(pinned.id, step: -1) }
        let reordered = CountdownTool(defaults: defaults)
        precondition(reordered.list.items.first == pinned && reordered.list.pinned == pinned)
        if CommandLine.arguments.contains("--live") {
            NSApp.setActivationPolicy(.accessory)
            NSApp.finishLaunching()
            func pumpEvents(_ duration: Double = 0.7) {
                let deadline = Date().addingTimeInterval(duration)
                while Date() < deadline {
                    if let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
                        NSApp.sendEvent(event)
                    }
                }
            }
            let keyboardWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 544, height: 464), styleMask: [.titled], backing: .buffered, defer: false)
            var choice: Date?
            keyboardWindow.contentView = NSHostingView(rootView: CountdownDatePicker(date: month, lunar: false, today: tool.today, cancel: {}, choose: { date, _ in choice = date }).padding(20))
            keyboardWindow.center()
            keyboardWindow.makeKeyAndOrderFront(nil)
            pumpEvents()
            func send(_ key: UInt16, _ text: String) {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: key == 36 ? [] : [.function, .numericPad], timestamp: 0, windowNumber: keyboardWindow.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: key)!
                if !keyboardWindow.performKeyEquivalent(with: event) { keyboardWindow.sendEvent(event) }
                pumpEvents()
            }
            send(124, "\u{F703}")
            send(36, "\r")
            keyboardWindow.orderOut(nil)
            precondition(choice == cal.date(byAdding: .day, value: 1, to: month), "Arrow and Return selected \(String(describing: choice))")
            print("PASS: keyboard navigation selects the next day")
            let sampleKey = "countdown.reminders.tests.\(UUID())"
            let sample = UserDefaults(suiteName: sampleKey)!
            defer { sample.removePersistentDomain(forName: sampleKey) }
            let alerts = CountdownTool(defaults: sample, now: { morning.addingTimeInterval(12 * 3600) })
            for offset in [5, 0, 1] {
                var entry = Countdown(date: cal.date(byAdding: .day, value: offset, to: morning)!)
                entry.name = "Test \(offset)"
                alerts.change { $0.save(entry, pinned: false) }
            }
            alerts.refresh()
            pumpEvents(0.15)
            let host = NSApp.windows.compactMap { $0.contentView as? NSHostingView<CountdownNotice> }.first!
            precondition(host.window!.isVisible && host.rootView.reminders.map(\.days) == [0, 1, 5])
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/countdown-notice.png"))
            host.rootView.dismiss()
            alerts.refresh()
            precondition(!NSApp.windows.contains { $0.isVisible && $0.contentView is NSHostingView<CountdownNotice> })
            alerts.stop()
            print("PASS: grouped reminder panel, dismiss and refresh")
            let strip = StatusStrip(segments: [tool.button])
            defer { strip.remove() }
            pumpEvents()
            tool.button.click()
            precondition(tool.button.expanded, "Failed to open, visible = \(strip.item.isVisible), frame = \(tool.button.frame)")
            pumpEvents()
            precondition(tool.button.expanded)
            let panel = NSApp.windows.first { $0.isVisible && $0.frame.height >= 464 && $0.frame.width >= 544 }
            guard let panel, let screen = panel.screen else { fatalError("Missing countdown popover") }
            print("Popover", panel.frame, "Visible screen", screen.visibleFrame)
            precondition(panel.frame.maxY <= screen.visibleFrame.maxY + 14 && panel.frame.minY >= screen.frame.minY)
            func checkDrag() {
                let before = tool.list.items
                func mouse(_ type: NSEvent.EventType, _ fraction: CGFloat) {
                    let pt = NSPoint(x: 145 + 250 * fraction, y: panel.frame.height - 150 - 148 * fraction)
                    let event = NSEvent.mouseEvent(with: type, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                    NSApp.postEvent(event, atStart: false)
                    pumpEvents(0.04)
                }
                mouse(.leftMouseDown, 0)
                for i in 0...20 { mouse(.leftMouseDragged, CGFloat(i) / 20) }
                precondition(tool.list.items == before, "Preview must not persist before mouse-up")
                mouse(.leftMouseUp, 1)
                pumpEvents()
                var expected = before
                expected.insert(expected.removeFirst(), at: 3)
                precondition(tool.list.items == expected && tool.list.pinned == pinned)
                precondition(CountdownTool(defaults: defaults).list.items == expected)
            }
            for count in 5...9 {
                var entry = Countdown(date: tool.today)
                entry.name = "Event \(count)"
                tool.change { $0.save(entry, pinned: false) }
                pumpEvents(0.35)
                if count == 5 || count == 9 { checkDrag() }
            }
            print("PASS: card drag with three rows and with overflow, saved order and pin")
            tool.change { $0.items = restored.list.items; $0.pinnedID = nil }
            tool.close()
            pumpEvents()
            precondition(!tool.button.expanded && strip.item.length == 28, "Expanded \(tool.button.expanded) length \(strip.item.length)")
            tool.change { $0.pinnedID = restored.list.pinnedID }
            print("PASS: live status popover open, unpin and resize on close")
        }
        tool.change { $0.remove($0.pinnedID!) }
        precondition(tool.button.image != nil)
        ToolFeature.countdown.setEnabled(false, in: defaults)
        tool.refresh()
        precondition(tool.button.isHidden && tool.list.items.count == 3)
        print("PASS: independent menu button, settings view, pin restore and disable")
    }
}

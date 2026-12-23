import AppKit

/// Real settings embed the hosting view in a constraint-driven NSTabView.
/// A manually framed, permanently visible preview misses display-cycle loops.
@main struct IMELayoutChecks {
    @MainActor static func main() {
        precondition(ProcessInfo.processInfo.environment["TACTORA_IME_ROOT"] == IMEPreferences.root.path)
        NSApplication.shared.setActivationPolicy(.accessory)
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 820, height: 680))
        let window = NSWindow(contentRect: root.bounds, styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        window.appearance = NSAppearance(named: .darkAqua)
        root.wantsLayer = true
        let tabs = NSTabView()
        tabs.wantsLayer = true
        tabs.tabViewType = .noTabsNoBorder
        tabs.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(tabs)
        NSLayoutConstraint.activate([
            tabs.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            tabs.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            tabs.topAnchor.constraint(equalTo: root.topAnchor, constant: 56),
            tabs.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16)
        ])
        let general = NSTabViewItem(identifier: "general")
        general.view = NSView()
        tabs.addTabViewItem(general)
        let item = NSTabViewItem(identifier: "inputMethod")
        let page = IMESettingsView.hosted()
        item.view = page
        tabs.addTabViewItem(item)
        window.contentView = root
        window.orderBack(nil)
        func pump() {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
            window.displayIfNeeded()
        }
        func preview(_ view: NSView) -> IMECandidateView? {
            if let candidate = view as? IMECandidateView { return candidate }
            for child in view.subviews { if let match = preview(child) { return match } }
            return nil
        }
        pump()
        for (i, skin) in IMESkin.allCases.enumerated() {
            tabs.selectTabViewItem(item)
            pump()
            guard let p = preview(page) else { fatalError("The candidate preview was not mounted") }
            // A tab can mount before its initial SwiftUI geometry update has
            // reached the preview. Establish a stable baseline before resizing.
            let deadline = Date(timeIntervalSinceNow: 2)
            while true {
                let previous = p.subviews
                let size = p.frame
                pump()
                if !previous.isEmpty && previous == p.subviews && p.frame == size { break }
                precondition(Date() < deadline, "Candidate preview never settled after mounting")
            }
            precondition(!p.candidateRows.isEmpty)
            let children = p.subviews
            let frame = p.frame
            for _ in 0..<3 {
                // SwiftUI may probe several sizes per display cycle. This must be read-only.
                window.setContentSize(NSSize(width: 820, height: 660))
                window.layoutIfNeeded()
                window.setContentSize(NSSize(width: 820, height: 680))
                window.layoutIfNeeded()
                precondition(children == p.subviews && p.frame == frame, "Measuring the settings changed the live candidate subviews")
            }
            var settings = IMEAppearance()
            settings.skin = skin
            settings.pageSize = 8
            settings.perRow = i + 1
            IMEPreferences.appearance = settings
            pump()
            precondition(p.candidateRows.flatMap { $0 }.count == 8)
            window.setContentSize(NSSize(width: 790, height: 660))
            pump()
            precondition(p.candidateRows.flatMap { $0 }.count == 8 && p.frame.width <= page.frame.width)
            window.setContentSize(NSSize(width: 820, height: 680))
            pump()
            tabs.selectTabViewItem(general)
            pump()
        }
        print("PASS: repeated settings tab switches, live theme changes and side-effect-free sizing")
    }
}

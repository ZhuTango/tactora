import AppKit

/// Exercise AppKit's native menu bar placement, including the interval between
/// changing the button width and receiving a new window origin from macOS.
@main @MainActor
struct StatusStripChecks {
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let bar = NSStatusBar.system
        let neighbor = bar.statusItem(withLength: 24)
        neighbor.button?.image = NSImage(systemSymbolName: "network", accessibilityDescription: nil)
        defer { bar.removeStatusItem(neighbor) }

        let tools = StatusSegment()
        tools.segmentWidth = 136
        tools.image = ToolIcon.readingsImage([("72°", "4260"), ("CPU", "92%")])
        let proxy = StatusSegment()
        func render(connected: Bool, upload: String = "58 B/s") {
            ProxyMenuReading(running: true, stale: false, system: connected, tunnel: false,
                             local: false, node: "美国01-×1", rates: (upload, "1.6 KB/s")).render(on: proxy)
        }
        render(connected: false)
        let strip = StatusStrip(segments: [tools, proxy], autosaveName: "TactoraStatusStripTest") { button in
            button.identifier = NSUserInterfaceItemIdentifier("configured")
        }
        defer { strip.remove() }

        func screenFrame(_ item: NSStatusItem) -> NSRect? {
            guard let button = item.button, let window = button.window,
                  window.frame.height > 0, !button.bounds.isEmpty else { return nil }
            return window.convertToScreen(button.convert(button.bounds, to: nil))
        }

        // New items have no on-screen frame until AppKit places them. Inspect
        // every placed frame, including the synchronous one, then require a
        // measured final position so a missing button cannot pass the test.
        func measure(_ step: String) -> Bool {
            guard let frame = screenFrame(strip.item), let other = screenFrame(neighbor) else { return false }
            precondition(frame.intersection(other).isEmpty, "\(step): strip \(frame) overlaps neighbor \(other)")
            return true
        }
        func check(_ step: String, proxyWidth: CGFloat) {
            _ = measure(step)
            let start = ProcessInfo.processInfo.systemUptime
            while true {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
                let placed = measure(step)
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                if placed && elapsed >= 0.15 { break }
                precondition(elapsed < 2, "\(step): native status items did not appear")
            }
            let host = strip.item.button!
            precondition(host.identifier?.rawValue == "configured")
            let width = tools.segmentWidth + proxyWidth
            precondition(strip.item.length == width && host.image?.size.width == width)
            precondition(host.bounds.width >= width && proxy.host === host && tools.host === host)
            precondition(proxy.frame.minX == tools.frame.maxX && proxy.frame.maxX == width)
        }

        check("globe", proxyWidth: 28)
        render(connected: true)
        check("connect", proxyWidth: 102)
        let original = strip.item.button!
        for upload in ["1.2 KB/s", "327 KB/s", "12 MB/s", "0 B/s"] {
            let image = original.image
            render(connected: true, upload: upload)
            precondition(strip.item.button === original && original.image !== image)
            check("rate update", proxyWidth: 102)
        }
        render(connected: false)
        check("disconnect", proxyWidth: 28)
        print("PASS: native strip expansion, rate changes and globe fallback without neighbor overlap")

        let anchor = strip.item.button!
        proxy.expanded = true
        render(connected: true)
        check("panel open", proxyWidth: 28)
        precondition(strip.item.button === anchor, "An open panel must retain its anchor")
        proxy.expanded = false
        check("panel closed", proxyWidth: 102)
        print("PASS: expansion waits for panel dismissal and updates the proxy anchor")
    }
}

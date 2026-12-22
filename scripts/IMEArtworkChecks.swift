#if !IME_TESTS
#error("Run scripts/test-ime-artwork.sh with isolated input method preferences")
#endif
import AppKit

private final class ArtworkSheet: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 1).setFill()
        dirtyRect.fill()
    }
}

@main @MainActor struct IMEArtworkChecks {
    static let words = ["长离", "常理", "厂里", "昌黎", "常例", "常礼", "长立", "场里", "长利"]
    static let available = NSSize(width: 700, height: 600)

    static func main() throws {
        let env = ProcessInfo.processInfo.environment
        precondition(env["TACTORA_IME_ROOT"] == IMEPreferences.root.path)
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: .darkAqua)

        var scenes: [IMEChangli] = [.flame, .moon, .snow]
        if env["IME_OFFICIAL_ART_DIR"]?.isEmpty == false { scenes += [.portrait, .studio] }
        var styles = scenes.map { scene in
            var style = IMEAppearance()
            style.skin = .changli
            style.changli = scene
            return style
        }
        for skin in IMESkin.allCases where skin != .changli {
            var style = IMEAppearance()
            style.skin = skin
            styles.append(style)
        }
        for style in styles {
            let art = IMEArtwork(style.skin, style.changli)
            precondition(art.image(for: .panel) != nil, "Cannot decode artwork for \(style)")
        }

        let output = env["IME_PREVIEW"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        try capture(styles.map { panel($0, grid: false) }, columns: 1, file: output?.appendingPathComponent("artwork.png"))
        try capture(styles.map { panel($0, grid: true) }, columns: 2, file: output?.appendingPathComponent("artwork-grid.png"))
        print("PASS: \(styles.count) native candidate themes, 9×1 compact and 4×2 regular at 2×")
    }

    private static func panel(_ input: IMEAppearance, grid: Bool) -> IMECandidateView {
        var style = input
        style.pageSize = grid ? 8 : 9
        style.perRow = grid ? 4 : 9
        style.fontSize = grid ? 17 : 13
        style.spacing = grid ? .regular : .compact
        let view = IMECandidateView()
        let size = view.render(words: Array(words.prefix(style.pageSize)), highlighted: grid ? 5 : 0,
                               header: "轻量 · 雾凇拼音", page: "第 1 页", style: style, available: available)
        view.layoutSubtreeIfNeeded()
        let expected = grid ? [Array(0..<4), Array(4..<8)] : [Array(0..<9)]
        precondition(view.candidateRows == expected, "Unexpected wrapping \(view.candidateRows) for \(style)")
        precondition(size == view.bounds.size && size.width <= available.width && size.height <= available.height)
        precondition(view.subviews.allSatisfy { view.bounds.contains($0.frame) }, "Overflow for \(style)")

        let buttons = view.subviews.compactMap { $0 as? NSButton }.sorted { $0.tag < $1.tag }
        var selected: [Int] = []
        view.onSelect = { selected.append($0) }
        for (index, button) in buttons.enumerated() {
            precondition(button.tag == index && !button.frame.isEmpty)
            precondition(!buttons.prefix(index).contains { $0.frame.intersects(button.frame) }, "Overlapping candidates")
            precondition(button.sendAction(button.action, to: button.target))
        }
        precondition(selected == expected.flatMap { $0 }, "Candidate action mismatch for \(style)")
        view.onSelect = nil
        return view
    }

    // A flipped offscreen hierarchy preserves AppKit text, clipping and image orientation.
    // Explicit pixel and point dimensions make the output independent of the active screen.
    private static func capture(_ panels: [IMECandidateView], columns: Int, file: URL?) throws {
        let gap: CGFloat = 18
        let width = ceil(panels.map { $0.frame.width }.max()!)
        let height = ceil(panels.map { $0.frame.height }.max()!)
        let rows = (panels.count + columns - 1) / columns
        let sheet = ArtworkSheet(frame: NSRect(x: 0, y: 0, width: gap + CGFloat(columns) * (width + gap),
                                               height: gap + CGFloat(rows) * (height + gap)))
        for (i, panel) in panels.enumerated() {
            let x = gap + CGFloat(i % columns) * (width + gap) + floor((width - panel.frame.width) / 2)
            let y = gap + CGFloat(i / columns) * (height + gap) + floor((height - panel.frame.height) / 2)
            panel.setFrameOrigin(NSPoint(x: x, y: y))
            sheet.addSubview(panel)
        }
        sheet.layoutSubtreeIfNeeded()
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(sheet.bounds.width * 2),
                                      pixelsHigh: Int(sheet.bounds.height * 2), bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.size = sheet.bounds.size
        sheet.cacheDisplay(in: sheet.bounds, to: bitmap)
        if let file {
            try bitmap.representation(using: .png, properties: [:])!.write(to: file, options: .atomic)
        }
        // Check the actual rendered right edge so a fallback to the same picture is visible to CI.
        var samples = Set<[NSColor]>()
        for panel in panels {
            let colors = stride(from: 10, through: 90, by: 4).map { dx in
                bitmap.colorAt(x: Int(panel.frame.maxX * 2) - dx * 2, y: Int(panel.frame.midY * 2))!
            }
            precondition(samples.insert(colors).inserted, "Duplicate or empty candidate artwork")
        }
    }
}

#if !IME_TESTS
#error("Run scripts/test-ime-artwork.sh with isolated input method preferences")
#endif
import AppKit

private final class ArtworkSheet: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

@main @MainActor struct IMEArtworkChecks {
    static let words = ["长离", "常理", "厂里", "昌黎", "常例", "常礼", "长立", "场里", "长利"]
    static let compactWords = ["sf", "是否", "三方", "书房", "舒服", "师父", "沙发", "算法", "释放"]
    static let available = NSSize(width: 700, height: 600)

    static func main() throws {
        let env = ProcessInfo.processInfo.environment
        precondition(env["TACTORA_IME_ROOT"] == IMEPreferences.root.path)
        NSApplication.shared.setActivationPolicy(.prohibited)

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
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let suffix = appearance == .darkAqua ? "" : "-light"
            try capture(styles.map { panel($0, grid: false) }, columns: 1,
                        file: output?.appendingPathComponent("artwork\(suffix).png"))
            try capture(styles.map { panel($0, grid: true) }, columns: 2,
                        file: output?.appendingPathComponent("artwork-grid\(suffix).png"))
        }
        print("PASS: \(styles.count) native themes in light and dark, compact 9×1 and paged 4×2 at 2×")
        print("PASS: stable highlights, optional numbers, page visibility, long-word wrapping and clicks")
    }

    private static func controls(_ view: IMECandidateView, page: Int? = nil) -> [NSButton] {
        let buttons = view.subviews.compactMap { $0 as? NSButton }.sorted { $0.tag < $1.tag }
        let labels = view.subviews.compactMap { $0 as? NSTextField }
        precondition(labels.map(\.stringValue) == (page.map { [String($0)] } ?? []),
                     "Display a page number only after the first page")
        let visible: [NSView] = buttons + labels
        for (index, item) in visible.enumerated() {
            precondition(!item.frame.isEmpty && view.bounds.contains(item.frame), "Clipped candidate or page")
            precondition(!visible.prefix(index).contains { $0.frame.intersects(item.frame) },
                         "Overlapping candidate or page")
        }
        return buttons
    }

    private static func panel(_ input: IMEAppearance, grid: Bool) -> IMECandidateView {
        var style = input
        style.pageSize = grid ? 8 : 9
        style.perRow = grid ? 4 : 9
        style.fontSize = grid ? 17 : 13
        style.spacing = grid ? .regular : .compact
        let view = IMECandidateView()
        let items = grid ? Array(words.prefix(style.pageSize)) : compactWords
        let expectedPage = grid ? 2 : nil
        let page = grid ? 1 : 0
        let original = view.render(words: items, highlighted: items.count - 1, page: page,
                                   style: style, available: available)
        let frames = controls(view, page: expectedPage).map(\.frame)
        let size = view.render(words: items, highlighted: grid ? 5 : 0, page: page,
                               style: style, available: available)
        view.layoutSubtreeIfNeeded()
        let expected = grid ? [Array(0..<4), Array(4..<8)] : [Array(0..<9)]
        precondition(view.candidateRows == expected, "Unexpected wrapping \(view.candidateRows) for \(style)")
        precondition(size == view.bounds.size && size.width <= available.width && size.height <= available.height)
        let buttons = controls(view, page: expectedPage)
        precondition(size == original && buttons.map(\.frame) == frames, "Highlight moved the candidate grid")
        precondition(buttons.map(\.toolTip) == items.map(Optional.some))
        if !grid { precondition(size.height <= 50, "Compact strip still reserves a header") }
        if style.skin != .system {
            let textEdge = buttons.map { $0.frame.maxX }.max()!
            precondition(size.width - textEdge >= 50, "No room for the illustration")
        }
        var selected: [Int] = []
        view.onSelect = { selected.append($0) }
        for (index, button) in buttons.enumerated() {
            precondition(button.tag == index)
            precondition(button.sendAction(button.action, to: button.target))
        }
        precondition(selected == expected.flatMap { $0 }, "Candidate action mismatch for \(style)")
        view.onSelect = nil

        if !grid {
            let plain = IMECandidateView()
            style.showNumbers = false
            style.showHeader = false
            let unnumbered = plain.render(words: items, highlighted: 0, page: 1, style: style, available: available)
            let plainButtons = controls(plain)
            precondition(plainButtons.count == buttons.count && unnumbered.width < size.width)
            style.fontSize = 26
            let narrow = NSSize(width: 375, height: 600)
            let long = String(repeating: "方寸", count: 64)
            let wrapped = plain.render(words: [long, "😂", "→", "是否"], highlighted: 0, page: 1,
                                       style: style, available: narrow)
            precondition(wrapped.width <= narrow.width && plain.candidateRows.count >= 2)
            precondition(controls(plain).first?.toolTip == long)
        }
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
        // Dynamic colors must resolve for the sheet being drawn, including
        // after switching the system appearance in this same process.
        for panel in panels {
            guard let button = panel.subviews.compactMap({ $0 as? NSButton }).first(where: { $0.tag == 1 }) else {
                preconditionFailure("Missing second candidate")
            }
            let frame = sheet.convert(button.bounds, from: button)
            let start = frame.minX + floor((frame.width - button.attributedTitle.size().width) / 2)
            let end = start + button.attributedTitle.attributedSubstring(from: NSRange(location: 0, length: 1)).size().width
            func luminance(_ x: Int, _ y: Int) -> CGFloat {
                let color = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                func linear(_ c: CGFloat) -> CGFloat {
                    c < 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
                    + 0.0722 * linear(color.blueComponent)
            }
            let base = luminance(Int(start * 2), Int(frame.minY * 2) + 1)
            var contrast: CGFloat = 1
            for y in Int(frame.minY * 2)..<Int(frame.maxY * 2) {
                for x in Int(start * 2)..<Int(end * 2) {
                    let ink = luminance(x, y)
                    contrast = max(contrast, (max(base, ink) + 0.05) / (min(base, ink) + 0.05))
                }
            }
            precondition(contrast >= 4.5, "Candidate number contrast is only \(contrast)")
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

import AppKit

struct IMEPalette {
    let background, end, text, secondary, highlight, selected: NSColor

    init(_ skin: IMESkin) {
        func rgb(_ value: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        let colors: (Int, Int, Int, Int, Int, Int)
        switch skin {
        case .system:
            background = .windowBackgroundColor
            end = .windowBackgroundColor
            text = .labelColor
            secondary = .secondaryLabelColor
            highlight = .controlAccentColor
            selected = .alternateSelectedControlTextColor
            return
        case .changli: colors = (0x24161e, 0x511b26, 0xfff3e6, 0xffca89, 0xb72f32, 0xfff9e8)
        case .bamboo: colors = (0xeef6ec, 0xdceee3, 0x123a32, 0x396853, 0x126555, 0xffffff)
        case .ocean: colors = (0xf3f9ff, 0xdceaff, 0x162f55, 0x395f8a, 0x1e5fbf, 0xffffff)
        case .sakura: colors = (0xfff6f5, 0xffe8ef, 0x552738, 0x8c455e, 0xa8325b, 0xffffff)
        case .twilight: colors = (0x181b30, 0x32294d, 0xf3efff, 0xc1b5ef, 0xb7a0ff, 0x1d1239)
        }
        background = rgb(colors.0)
        end = rgb(colors.1)
        text = rgb(colors.2)
        secondary = rgb(colors.3)
        highlight = rgb(colors.4)
        selected = rgb(colors.5)
    }
}

private final class IMECandidateButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Used by both the input method and the preferences preview. Row indexes
/// reflect actual wrapping, including narrow displays and long candidates.
final class IMECandidateView: NSView {
    override var isFlipped: Bool { true }
    var onSelect: ((Int) -> Void)?
    private(set) var candidateRows: [[Int]] = []
    private var palette = IMEPalette(.system)
    private var portraitWidth: CGFloat = 0
    static let portrait: NSImage? = {
        #if IME_TESTS
        return NSImage(contentsOfFile: "Resources/InputMethod/Changli.png")
        #else
        return Bundle.main.url(forResource: "Changli", withExtension: "png").flatMap(NSImage.init(contentsOf:))
        #endif
    }()

    override func draw(_ dirtyRect: NSRect) {
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        outline.addClip()
        let fadeEnd = max(1, bounds.width - portraitWidth - 24)
        NSGradient(starting: palette.background, ending: palette.end)?.draw(
            from: .zero, to: NSPoint(x: fadeEnd, y: 0), options: .drawsAfterEndingLocation)
        if portraitWidth > 0, let image = Self.portrait {
            let side = min(portraitWidth + 24, max(80, bounds.height * 1.16))
            let region = NSRect(x: bounds.maxX - side, y: floor((bounds.height - side) / 2),
                                width: side, height: side)
            image.draw(in: region, from: .zero, operation: .sourceOver, fraction: 1,
                       respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            let clear = palette.end.withAlphaComponent(0)
            NSGradient(starting: palette.end, ending: clear)?.draw(in: NSRect(
                x: region.minX, y: region.minY, width: side * 0.36, height: side), angle: 0)
            if bounds.height > side {
                for (y, start, end) in [(region.minY, palette.end, clear), (region.maxY - 0.22 * side, clear, palette.end)] {
                    NSGradient(starting: start, ending: end)?.draw(in: NSRect(
                        x: region.minX, y: y, width: side, height: side * 0.22), angle: 90)
                }
            }
        }
        palette.secondary.withAlphaComponent(0.32).setStroke()
        outline.lineWidth = 1.5
        outline.stroke()
    }

    func clear() {
        subviews.forEach { $0.removeFromSuperview() }
        candidateRows.removeAll(keepingCapacity: true)
    }

    @objc private func choose(_ sender: NSButton) { onSelect?(sender.tag) }

    @discardableResult
    func render(words: [String], highlighted: Int, header: String, page: String, hint: String = "",
                isError: Bool = false, preview: String? = nil, style: IMEAppearance, available: NSSize) -> NSSize {
        clear()
        palette = IMEPalette(style.skin)
        let font = CGFloat(style.fontSize)
        let spacing: CGFloat = style.spacing == .regular ? 0 : (style.spacing == .compact ? -4 : 5)
        let margin: CGFloat = 8
        let rowHeight = font + 15 + spacing
        let gap: CGFloat = 3
        let showHeader = style.showHeader || preview != nil
        let showArt = style.skin == .changli && style.showPortrait && available.width > 290 && preview == nil
        portraitWidth = showArt ? (words.count > style.perRow || !hint.isEmpty ? 108 : 82) : 0
        let limit = max(60, min(760, available.width) - 2 * margin - portraitWidth)
        var width = min(limit, showHeader ? 186 : 80)
        var y: CGFloat = showHeader ? 30 : margin
        let footer = NSTextField(wrappingLabelWithString: hint)
        footer.font = .systemFont(ofSize: 12)
        footer.textColor = isError ? palette.text : palette.secondary
        if !hint.isEmpty { width = max(width, min(limit, ceil(footer.intrinsicContentSize.width) + 16)) }

        if let preview {
            let label = NSTextField(wrappingLabelWithString: preview)
            label.font = .systemFont(ofSize: font)
            label.textColor = palette.text
            let singleLine = (preview as NSString).size(withAttributes: [.font: label.font!]).width
            width = max(width, min(limit, 450, ceil(singleLine) + 28))
            label.preferredMaxLayoutWidth = width - 20
            let fullHeight = ceil(label.intrinsicContentSize.height) + 6
            let height = min(fullHeight, max(42, available.height * 0.4))
            let scroll = NSScrollView(frame: NSRect(x: margin + 6, y: y, width: width - 12, height: height))
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = fullHeight > height
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            label.frame = NSRect(x: 0, y: 0, width: width - 12, height: fullHeight)
            scroll.documentView = label
            addSubview(scroll)
            label.scrollToVisible(NSRect(x: 0, y: label.isFlipped ? 0 : fullHeight - 1, width: 1, height: 1))
            y += height
        } else {
            var x: CGFloat = 0
            for (offset, word) in words.enumerated() {
                let selected = highlighted == offset
                let item = IMECandidateButton(title: "", target: self, action: #selector(choose(_:)))
                item.tag = offset
                item.isBordered = false
                item.bezelStyle = .regularSquare
                item.setButtonType(.momentaryChange)
                item.wantsLayer = true
                item.layer?.cornerRadius = 7
                if selected {
                    item.layer?.backgroundColor = palette.highlight.cgColor
                    if style.skin == .changli {
                        item.layer?.borderColor = palette.secondary.cgColor
                        item.layer?.borderWidth = 1
                    }
                }
                let title = NSMutableAttributedString()
                if style.showNumbers {
                    title.append(NSAttributedString(string: "\(offset + 1)  ", attributes: [
                        .foregroundColor: selected ? palette.selected.withAlphaComponent(0.86) : palette.secondary,
                        .font: NSFont.monospacedDigitSystemFont(ofSize: max(11, font - 5), weight: .medium)
                    ]))
                }
                title.append(NSAttributedString(string: word, attributes: [
                    .foregroundColor: selected ? palette.selected : palette.text,
                    .font: NSFont.systemFont(ofSize: font, weight: .medium)
                ]))
                let itemWidth = min(limit, ceil(title.size().width) + 20 + 2 * spacing)
                if x > 0 && (candidateRows.last?.count == style.perRow || x + itemWidth > limit) {
                    x = 0
                    y += rowHeight + gap
                }
                if x == 0 { candidateRows.append([]) }
                candidateRows[candidateRows.count - 1].append(offset)
                item.frame = NSRect(x: x + margin, y: y, width: itemWidth, height: rowHeight)
                item.attributedTitle = title
                item.lineBreakMode = .byTruncatingTail
                item.toolTip = word
                item.setAccessibilityLabel("\(offset + 1)  \(word)")
                addSubview(item)
                width = max(width, x + itemWidth)
                x += itemWidth + gap
            }
            y += rowHeight
        }
        if showHeader {
            let title = NSTextField(labelWithString: header)
            title.font = .systemFont(ofSize: 12, weight: .medium)
            title.textColor = palette.secondary
            title.frame = NSRect(x: margin + 6, y: 7, width: max(1, width - 62), height: 18)
            title.lineBreakMode = .byTruncatingTail
            addSubview(title)
            if !page.isEmpty && preview == nil {
                let index = NSTextField(labelWithString: page)
                index.alignment = .right
                index.textColor = palette.secondary
                index.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
                index.frame = NSRect(x: margin + width - 60, y: 8, width: 55, height: 17)
                addSubview(index)
            }
        }
        if !hint.isEmpty {
            footer.preferredMaxLayoutWidth = width - 12
            let height = ceil(footer.intrinsicContentSize.height)
            footer.frame = NSRect(x: margin + 6, y: y + 5, width: width - 12, height: height)
            addSubview(footer)
            y += height + 7
        }
        let size = NSSize(width: width + 2 * margin + portraitWidth, height: y + margin)
        setFrameSize(size)
        needsDisplay = true
        return size
    }
}

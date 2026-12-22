import AppKit

private final class IMECandidateButton: NSButton {
    var palette = IMEPalette(.system)
    var skin = IMESkin.system
    var selected = false
    private var hover = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }

    override func draw(_ dirtyRect: NSRect) {
        let radius: CGFloat
        switch skin {
        case .changli: radius = 6
        case .bamboo: radius = 4
        case .ocean, .sakura: radius = bounds.height / 2
        case .twilight: radius = 10
        case .system: radius = 7
        }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        if selected {
            let light = palette.highlight.blended(withFraction: 0.12, of: .white) ?? palette.highlight
            NSGradient(starting: light, ending: palette.highlight)?.draw(in: shape, angle: 65)
            if skin == .changli || skin == .twilight {
                palette.accent.withAlphaComponent(0.78).setStroke()
                shape.lineWidth = 1
                shape.stroke()
            }
        }
        if hover || isHighlighted {
            (selected ? palette.selected : palette.text).withAlphaComponent(isHighlighted ? 0.18 : 0.09).setFill()
            shape.fill()
        }
        let size = attributedTitle.size()
        let inset = max(4, floor((bounds.width - size.width) / 2))
        attributedTitle.draw(with: NSRect(x: inset, y: floor((bounds.height - size.height) / 2),
                                          width: bounds.width - 2 * inset, height: ceil(size.height) + 1),
                             options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// The input method and settings share the same layout, hit targets and drawing.
final class IMECandidateView: NSView {
    override var isFlipped: Bool { true }
    var onSelect: ((Int) -> Void)?
    private(set) var candidateRows: [[Int]] = []
    private var palette = IMEPalette(.system)
    private var artwork = IMEArtwork(.system, .flame)
    private var artWidth: CGFloat = 0
    private var showHeader = true
    private var titleEnd: CGFloat = 0

    override func draw(_ dirtyRect: NSRect) {
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 13, yRadius: 13)
        outline.addClip()
        let edge = bounds.width - artWidth
        NSGradient(starting: palette.background, ending: palette.end)?.draw(
            from: .zero, to: NSPoint(x: edge - artWidth * 0.35, y: 0), options: .drawsAfterEndingLocation)
        if artWidth > 0 {
            let width = artWidth * 1.35
            let height = min(bounds.height, width * 0.88)
            let rect = NSRect(x: bounds.width - width, y: floor((bounds.height - height) / 2),
                              width: width, height: height)
            artwork.draw(in: rect, placement: .panel)
            let clear = palette.end.withAlphaComponent(0)
            // An opaque stop under the last candidate keeps even long words readable.
            NSGradient(colors: [palette.end, palette.end.withAlphaComponent(0.96), clear],
                       atLocations: [0, 0.47, 1], colorSpace: .sRGB)?.draw(
                in: NSRect(x: rect.minX - 1, y: rect.minY, width: width * 0.51, height: height), angle: 0)
            if height < bounds.height {
                for (y, start, end) in [(rect.minY, palette.end, clear), (rect.maxY - height * 0.23, clear, palette.end)] {
                    NSGradient(starting: start, ending: end)?.draw(
                        in: NSRect(x: rect.minX, y: y, width: width, height: height * 0.23), angle: 90)
                }
            }
        }
        if showHeader && artwork.skin != .system && edge > 200 {
            if artWidth > 0 {
                artwork.drawDetail(in: NSRect(x: titleEnd, y: 4, width: edge - 72 - titleEnd, height: 20),
                                   color: palette.accent)
            }
            let rule = NSBezierPath()
            rule.move(to: NSPoint(x: 14, y: 27.5))
            rule.line(to: NSPoint(x: edge - 13, y: 27.5))
            palette.secondary.withAlphaComponent(0.21).setStroke()
            rule.lineWidth = 0.65
            rule.stroke()
            if artwork.skin == .twilight || artwork.skin == .changli {
                let jewel = NSBezierPath()
                for (i, point) in [NSPoint(x: edge - 15, y: 25), NSPoint(x: edge - 11, y: 27.5),
                                   NSPoint(x: edge - 15, y: 30), NSPoint(x: edge - 19, y: 27.5)].enumerated() {
                    if i == 0 { jewel.move(to: point) } else { jewel.line(to: point) }
                }
                palette.accent.setFill()
                jewel.fill()
            }
        }
        palette.secondary.withAlphaComponent(0.38).setStroke()
        outline.lineWidth = 1.2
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
        palette = IMEPalette(style.skin, style.changli)
        artwork = IMEArtwork(style.skin, style.changli)
        let font = CGFloat(style.fontSize)
        let spacing: CGFloat = style.spacing == .regular ? 0 : (style.spacing == .compact ? -4 : 5)
        let margin: CGFloat = 8
        let rowHeight = font + 15 + spacing
        let gap: CGFloat = 3
        showHeader = style.showHeader || preview != nil
        let illustrated = style.skin != .system && style.showPortrait && available.width >= 310 && preview == nil
        let maxWidth = min(780, available.width)
        let preferred: CGFloat = !showHeader ? 80 : (words.count > style.perRow || !hint.isEmpty ? 164 : 134)
        artWidth = illustrated ? min(preferred, floor(maxWidth * 0.30)) : 0
        let limit = max(60, maxWidth - 2 * margin - artWidth)
        var width = min(limit, showHeader ? 186 : 80)
        var y: CGFloat = showHeader ? 33 : margin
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
                item.palette = palette
                item.skin = style.skin
                item.selected = selected
                item.setAccessibilityValue(selected ? 1 : 0)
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
            title.font = .systemFont(ofSize: 11.5, weight: .regular)
            titleEnd = ceil(title.intrinsicContentSize.width) + 28
            title.textColor = palette.secondary
            title.frame = NSRect(x: margin + 6, y: 7, width: max(1, width - 62), height: 18)
            title.lineBreakMode = .byTruncatingTail
            addSubview(title)
            if !page.isEmpty && preview == nil {
                let index = NSTextField(labelWithString: page)
                index.alignment = .right
                index.textColor = palette.secondary
                index.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                index.frame = NSRect(x: margin + width - 60, y: 7, width: 55, height: 17)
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
        let size = NSSize(width: width + 2 * margin + artWidth, height: y + margin)
        setFrameSize(size)
        needsDisplay = true
        return size
    }
}

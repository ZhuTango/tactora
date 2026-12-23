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
        case .changli: radius = 8
        case .bamboo: radius = 4
        case .ocean, .sakura: radius = bounds.height / 2
        case .twilight: radius = 10
        case .system: radius = 7
        }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        if selected {
            if skin == .changli {
                // Lacquered edge and offset facets echo the portrait's gilded feathers.
                let gleam = palette.selected.brightnessComponent < 0.5
                    ? palette.highlight.blended(withFraction: 0.65, of: .white) : palette.highlight
                NSGradient(starting: gleam ?? palette.highlight, ending: palette.highlight)?.draw(in: shape, angle: -58)
                NSGraphicsContext.saveGraphicsState()
                shape.addClip()
                let facet = NSBezierPath()
                facet.move(to: NSPoint(x: bounds.maxX - 10, y: 0))
                facet.line(to: NSPoint(x: bounds.maxX, y: bounds.height * 0.6))
                facet.line(to: NSPoint(x: bounds.maxX, y: 0))
                facet.close()
                palette.selected.withAlphaComponent(0.15).setFill()
                facet.fill()
                NSGraphicsContext.restoreGraphicsState()
                palette.accent.withAlphaComponent(0.88).setStroke()
                shape.lineWidth = 1
                shape.stroke()
            } else {
                palette.highlight.setFill()
                shape.fill()
            }
        }
        if hover || isHighlighted {
            (selected ? palette.selected : palette.text).withAlphaComponent(isHighlighted ? 0.13 : 0.07).setFill()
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
    private var pageFrame: NSRect = .zero

    override func draw(_ dirtyRect: NSRect) {
        let radius = min(12, bounds.height * 0.28)
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        outline.addClip()
        let edge = bounds.width - artWidth
        let phoenix = artwork.skin == .changli
        let middle = palette.background.blended(withFraction: phoenix ? 0.34 : 0.6, of: palette.end) ?? palette.background
        NSGradient(colors: [palette.background, middle, palette.end], atLocations: [0, 0.61, 1],
                   colorSpace: .sRGB)?.draw(from: .zero, to: NSPoint(x: max(1, edge - artWidth * 0.35 - 1), y: 0),
                                             options: .drawsAfterEndingLocation)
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
            let plume = NSRect(x: edge - 4, y: bounds.midY - 10,
                               width: artWidth * (phoenix ? 0.34 : 0.50), height: 20)
            artwork.drawDetail(in: plume, color: palette.accent)
        }
        if phoenix {
            // A thin rim of reflected light, with sparks only in the illustration gutter.
            let clear = palette.accent.withAlphaComponent(0)
            NSGradient(colors: [clear, palette.accent.withAlphaComponent(0.72), clear])?.draw(
                in: NSRect(x: 0, y: 0.6, width: bounds.width, height: 1), angle: 0)
            if artWidth > 0 {
                drawPlumage(edge: edge)
                for (x, y, r) in [(0.08, 0.62, 1.6), (0.18, 0.25, 2.4), (0.26, 0.76, 1.3), (0.33, 0.15, 1.0)] {
                    let point = NSPoint(x: edge + artWidth * x, y: bounds.height * y)
                    let fleck = NSBezierPath()
                    fleck.move(to: NSPoint(x: point.x - r, y: point.y + 0.6))
                    fleck.line(to: NSPoint(x: point.x + r * 0.3, y: point.y - r))
                    fleck.line(to: NSPoint(x: point.x + r, y: point.y - 0.6))
                    fleck.line(to: NSPoint(x: point.x - r * 0.3, y: point.y + r))
                    fleck.close()
                    palette.accent.withAlphaComponent(0.86).setFill()
                    fleck.fill()
                }
            }
        }
        if !pageFrame.isEmpty {
            let chip = NSBezierPath(roundedRect: pageFrame, xRadius: 4, yRadius: 4)
            palette.secondary.withAlphaComponent(0.10).setFill()
            chip.fill()
            palette.secondary.withAlphaComponent(0.40).setStroke()
            chip.lineWidth = 0.7
            chip.stroke()
            // A second sheet distinguishes the page marker from a key number.
            let tab = NSBezierPath()
            tab.move(to: NSPoint(x: pageFrame.minX + 4, y: pageFrame.maxY + 2))
            tab.line(to: NSPoint(x: pageFrame.maxX - 2, y: pageFrame.maxY + 2))
            tab.curve(to: NSPoint(x: pageFrame.maxX + 2, y: pageFrame.maxY - 2),
                      controlPoint1: NSPoint(x: pageFrame.maxX, y: pageFrame.maxY + 2),
                      controlPoint2: NSPoint(x: pageFrame.maxX + 2, y: pageFrame.maxY))
            tab.line(to: NSPoint(x: pageFrame.maxX + 2, y: pageFrame.minY + 4))
            tab.lineWidth = 0.8
            tab.stroke()
        }
        palette.secondary.withAlphaComponent(phoenix ? 0.50 : 0.32).setStroke()
        outline.lineWidth = 1.2
        outline.stroke()
    }

    // Leave the type area clear. The rising strokes ride along the
    // bottom inset, then open up into the portrait's left margin.
    private func drawPlumage(edge: CGFloat) {
        let w = min(edge * 0.62, 215)
        let h = bounds.height
        let ink = palette.accent
        for i in 0..<3 {
            let layer = CGFloat(i)
            let path = NSBezierPath()
            path.move(to: NSPoint(x: edge - w + layer * 28, y: h - 1))
            path.curve(to: NSPoint(x: edge + artWidth * (0.35 - layer * 0.03), y: h - 22 + layer * 6),
                       controlPoint1: NSPoint(x: edge - w * 0.48, y: h - 11 + layer * 4),
                       controlPoint2: NSPoint(x: edge - 7, y: h + 12 - layer * 2))
            ink.withAlphaComponent(0.35 - layer * 0.07).setStroke()
            path.lineWidth = i == 1 ? 1.1 : 0.55
            path.stroke()
        }
    }

    func clear() {
        subviews.forEach { $0.removeFromSuperview() }
        candidateRows.removeAll(keepingCapacity: true)
        pageFrame = .zero
        artWidth = 0
    }

    func renderLanguage(_ text: String, style: IMEAppearance) -> NSSize {
        clear()
        palette = IMEPalette(style.skin, style.changli)
        artwork = IMEArtwork(style.skin, style.changli)
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.textColor = palette.text
        label.alignment = .center
        label.frame = NSRect(x: 2, y: 6, width: 42, height: 21)
        addSubview(label)
        setFrameSize(NSSize(width: 46, height: 32))
        needsDisplay = true
        return bounds.size
    }

    @objc private func choose(_ sender: NSButton) { onSelect?(sender.tag) }

    @discardableResult
    func render(words: [String], highlighted: Int, page: Int = 0, hint: String = "",
                isError: Bool = false, preview: String? = nil, style: IMEAppearance, available: NSSize) -> NSSize {
        clear()
        palette = IMEPalette(style.skin, style.changli)
        artwork = IMEArtwork(style.skin, style.changli)
        let font = CGFloat(style.fontSize)
        let spacing: CGFloat = style.spacing == .regular ? 0 : (style.spacing == .compact ? -4 : 5)
        let margin: CGFloat = 7
        let rowHeight = font + 20 + spacing
        let gap: CGFloat = 2
        let illustrated = style.skin != .system && style.showPortrait && available.width >= 310 && preview == nil
        let maxWidth = min(780, available.width)
        let preferred: CGFloat = words.count > style.perRow || !hint.isEmpty ? 138 : 108
        artWidth = illustrated ? min(preferred, floor(maxWidth * 0.28)) : 0
        let pageText = page > 0 && style.showHeader && preview == nil ? String(page + 1) : ""
        let pageWidth: CGFloat = pageText.isEmpty ? 0 : CGFloat(max(1, pageText.count)) * 8 + 19
        let limit = max(60, maxWidth - 2 * margin - artWidth - pageWidth)
        var width = min(limit, 48)
        var y = margin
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
                        .foregroundColor: selected ? palette.selected : palette.secondary,
                        .font: NSFont.monospacedDigitSystemFont(ofSize: max(10.5, font * 0.70), weight: .semibold)
                    ]))
                }
                title.append(NSAttributedString(string: word, attributes: [
                    .foregroundColor: selected ? palette.selected : palette.text,
                    .font: NSFont.systemFont(ofSize: font, weight: .medium)
                ]))
                let itemWidth = min(limit, max(rowHeight, ceil(title.size().width) + 21 + 2 * spacing))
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
        if !pageText.isEmpty {
            let index = NSTextField(labelWithString: pageText)
            index.alignment = .center
            index.textColor = palette.secondary
            index.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            let english = Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true
            index.setAccessibilityLabel(english ? "Page \(pageText)" : "第 \(pageText) 页")
            pageFrame = NSRect(x: margin + width + 6, y: margin + floor((rowHeight - 20) / 2),
                               width: pageWidth - 7, height: 20)
            index.frame = NSRect(x: pageFrame.minX, y: pageFrame.minY + 3, width: pageFrame.width, height: 15)
            addSubview(index)
        }
        if !hint.isEmpty {
            footer.preferredMaxLayoutWidth = width - 12
            let height = ceil(footer.intrinsicContentSize.height)
            footer.frame = NSRect(x: margin + 6, y: y + 5, width: width - 12, height: height)
            addSubview(footer)
            y += height + 7
        }
        let size = NSSize(width: width + 2 * margin + artWidth + pageWidth, height: y + margin)
        setFrameSize(size)
        needsDisplay = true
        return size
    }
}

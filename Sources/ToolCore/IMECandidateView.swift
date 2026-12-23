import AppKit

/// Only the glow moves. Selection, text color, hit targets and the word
/// committed by Space all change immediately on the original key event.
private final class IMESelectionGlow: NSView {
    var color = NSColor.clear
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 6), xRadius: 9, yRadius: 9)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 5
        shadow.shadowOffset = .zero
        shadow.shadowColor = color.withAlphaComponent(0.55)
        shadow.set()
        color.withAlphaComponent(0.42).setStroke()
        shape.lineWidth = 2
        shape.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let clear = color.withAlphaComponent(0)
        NSGradient(colors: [clear, color, clear])?.draw(
            in: NSRect(x: 5, y: 2, width: bounds.width - 10, height: 1.5), angle: 0)
    }
}

private final class IMECandidateButton: NSButton {
    var palette = IMEPalette(.system)
    var skin = IMESkin.system
    var selected = false
    var minimal = false
    var keycap = false
    private var surface: IMECandidateView? { superview as? IMECandidateView }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard surface?.onAction != nil else { return nil }
        let menu = NSMenu()
        let english = Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true
        let actions = [
            ("pin", "置顶", "Pin to top", "pin"),
            ("lower", "降低排序", "Move down", "arrow.down"),
            ("hide", "隐藏此候选", "Hide candidate", "eye.slash"),
            ("phrase", "添加到自定义短语", "Add to phrases", "text.badge.plus"),
            ("copy", "复制", "Copy", "doc.on.doc"),
            ("lookup", "查询词典", "Look up", "book")
        ]
        for (key, zh, en, icon) in actions {
            if key == "phrase" { menu.addItem(.separator()) }
            let item = NSMenuItem(title: english ? en : zh, action: #selector(performMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key
            item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
            menu.addItem(item)
        }
        return menu
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menu(for: event) else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func performMenuAction(_ item: NSMenuItem) {
        guard let action = item.representedObject as? String else { return }
        surface?.onAction?(tag, action)
    }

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
        switch minimal ? .system : skin {
        case .changli: radius = 8
        case .bamboo: radius = 4
        case .ocean, .sakura: radius = bounds.height / 2
        case .twilight: radius = 10
        case .system: radius = 7
        }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        if selected {
            if skin == .changli && !minimal {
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
                palette.highlight.imeMix(palette.selected, 0.10).setStroke()
                shape.lineWidth = 1
                shape.stroke()
            } else {
                if minimal || skin == .system {
                    palette.highlight.setFill()
                    shape.fill()
                } else {
                    let gleam = palette.highlight.imeMix(palette.selected.imeRGB == 0xffffff ? .black : .white, 0.14)
                    let edge = gleam.imeContrast(palette.selected) > 4.6 ? gleam : palette.highlight
                    NSGradient(starting: edge, ending: palette.highlight)?.draw(in: shape, angle: -62)
                }
            }
        }
        if hover || isHighlighted {
            (selected ? palette.selected : palette.text).withAlphaComponent(isHighlighted ? 0.13 : 0.07).setFill()
            shape.fill()
        }
        let size = attributedTitle.size()
        let inset = max(4, floor((bounds.width - size.width) / 2))
        if keycap {
            // Tie the number to its actual hotkey, only on the active word.
            let digit = attributedTitle.attributedSubstring(from: NSRange(location: 0, length: 1)).size()
            let capHeight = min(bounds.height - 6, ceil(digit.height) + 3)
            let cap = NSRect(x: inset - 3, y: floor((bounds.height - capHeight) / 2),
                             width: ceil(digit.width) + 6, height: capHeight)
            palette.selected.setFill()
            NSBezierPath(roundedRect: cap, xRadius: 4, yRadius: 4).fill()
        }
        attributedTitle.draw(with: NSRect(x: inset, y: floor((bounds.height - size.height) / 2),
                                          width: bounds.width - 2 * inset, height: ceil(size.height) + 1),
                             options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// The input method and settings share the same layout, hit targets and drawing.
final class IMECandidateView: NSView {
    override var isFlipped: Bool { true }
    var onSelect: ((Int) -> Void)?
    var onAction: ((Int, String) -> Void)?
    private var renderedStyle = IMEAppearance()
    private var renderedPage = 0
    private var glow: IMESelectionGlow?
    private var night: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard !subviews.isEmpty else { return }
        palette = IMEPalette(renderedStyle, dark: night)
        glow?.color = palette.highlight
        glow?.needsDisplay = true
        for child in subviews {
            if let button = child as? IMECandidateButton {
                button.palette = palette
                let title = NSMutableAttributedString(attributedString: button.attributedTitle)
                title.addAttribute(.foregroundColor, value: button.selected ? palette.selected : palette.text,
                                   range: NSRange(location: 0, length: title.length))
                if renderedStyle.showNumbers && (!button.selected || button.keycap) {
                    title.addAttribute(.foregroundColor, value: button.keycap ? palette.highlight : palette.secondary,
                                       range: NSRange(location: 0, length: min(title.length, String(button.tag + 1).count)))
                }
                button.attributedTitle = title
                button.needsDisplay = true
            } else if let label = child as? NSTextField {
                label.textColor = label.frame.intersects(pageFrame) ? palette.secondary : palette.text
            } else if let scroll = child as? NSScrollView, let text = scroll.documentView as? NSTextField {
                text.textColor = palette.text
            }
        }
        needsDisplay = true
    }
    private(set) var candidateRows: [[Int]] = []
    private var palette = IMEPalette(.system)
    private var artwork = IMEArtwork(.system, .flame)
    private var artWidth: CGFloat = 0
    private var pageFrame: NSRect = .zero

    override func draw(_ dirtyRect: NSRect) {
        let radius = min(renderedStyle.minimal ? 9 : 14, bounds.height * 0.31)
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        outline.addClip()
        let edge = bounds.width - artWidth
        let phoenix = !renderedStyle.minimal && artwork.skin == .changli && artwork.options.photo == nil
        let end = renderedStyle.minimal ? palette.background : palette.end
        let middle = palette.background.blended(withFraction: phoenix ? 0.34 : 0.6, of: end) ?? palette.background
        NSGradient(colors: [palette.background, middle, end], atLocations: [0, 0.61, 1],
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
        glow = nil
    }

    func renderLanguage(_ text: String, style: IMEAppearance) -> NSSize {
        clear()
        renderedStyle = style
        palette = IMEPalette(style, dark: night)
        artwork = IMEArtwork(style)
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
        let animate = style.motion && !style.minimal && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let previous = animate && window != nil && style == renderedStyle && renderedPage == page
            && glow != nil && subviews.compactMap({ ($0 as? NSButton)?.toolTip }) == words ? glow?.frame : nil
        clear()
        renderedStyle = style
        renderedPage = page
        palette = IMEPalette(style, dark: night)
        artwork = IMEArtwork(style)
        let font = CGFloat(style.fontSize)
        let spacing: CGFloat = style.spacing == .regular ? 0 : (style.spacing == .compact ? -4 : 5)
        let margin: CGFloat = style.minimal ? 4 : 7
        let rowHeight = font + (style.minimal ? 17 : 20) + spacing
        let gap: CGFloat = 2
        let illustrated = !style.minimal && (style.skin != .system || artwork.options.photo != nil)
            && style.showPortrait && artwork.options.opacity > 0 && available.width >= 310 && preview == nil
        let maxWidth = min(780, available.width)
        let preferred: CGFloat = words.count > style.perRow || !hint.isEmpty ? 142 : 118
        artWidth = illustrated ? min(floor(preferred * CGFloat(artwork.options.width) / 100), floor(maxWidth * 0.30)) : 0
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
                item.minimal = style.minimal
                item.keycap = selected && !style.minimal && style.showNumbers && offset < 9
                item.selected = selected
                item.setAccessibilityValue(selected ? 1 : 0)
                let title = NSMutableAttributedString()
                if style.showNumbers {
                    title.append(NSAttributedString(string: "\(offset + 1)  ", attributes: [
                        .foregroundColor: item.keycap ? palette.highlight : (selected ? palette.selected : palette.secondary),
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
                if selected && !style.minimal {
                    let destination = item.frame.insetBy(dx: -5, dy: -5)
                    let light = IMESelectionGlow(frame: previous ?? destination)
                    light.color = palette.highlight
                    light.setAccessibilityElement(false)
                    addSubview(light, positioned: .below, relativeTo: nil)
                    glow = light
                    if let previous, previous != destination {
                        light.wantsLayer = true
                        NSAnimationContext.runAnimationGroup { context in
                            context.duration = 0.14
                            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                            light.animator().frame = destination
                        }
                    }
                }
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

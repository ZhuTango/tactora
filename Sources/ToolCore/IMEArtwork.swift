import AppKit
import ImageIO

extension IMEChangli {
    var officialFile: String? {
        switch self {
        case .portrait: return "changli-498d3608.png"
        case .studio: return "changli-72d264b6.png"
        case .ink: return "changli-4c909364.png"
        default: return nil
        }
    }
}

struct IMEPalette {
    let background, end, text, secondary, highlight, selected, accent: NSColor

    private init(background: NSColor, end: NSColor, text: NSColor, secondary: NSColor,
                 highlight: NSColor, selected: NSColor, accent: NSColor) {
        self.background = background
        self.end = end
        self.text = text
        self.secondary = secondary
        self.highlight = highlight
        self.selected = selected
        self.accent = accent
    }

    init(_ skin: IMESkin, _ art: IMEChangli = .flame) {
        func rgb(_ value: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        let colors: (Int, Int, Int, Int, Int, Int, Int)
        switch skin {
        case .system:
            background = .windowBackgroundColor
            end = .controlBackgroundColor
            text = .labelColor
            secondary = NSColor(name: nil) { appearance in
                let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return NSColor(srgbRed: dark ? 0.76 : 0.31, green: dark ? 0.77 : 0.32,
                               blue: dark ? 0.80 : 0.36, alpha: 1)
            }
            // A user-selected accent can be anything from yellow to graphite.
            // Pick the higher-contrast foreground for the actual fill.
            let tint = (NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue)
            func linear(_ c: CGFloat) -> CGFloat {
                c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            let luminance = 0.2126 * linear(tint.redComponent) + 0.7152 * linear(tint.greenComponent)
                + 0.0722 * linear(tint.blueComponent)
            if (0.18...0.31).contains(luminance) {
                highlight = tint.blended(withFraction: 0.26, of: .black) ?? tint
                selected = .white
            } else {
                highlight = tint
                selected = luminance > 0.31 ? .black : .white
            }
            accent = .controlAccentColor
            return
        case .changli:
            switch art {
            case .ink: colors = (0x100e14, 0x331c25, 0xfff4ef, 0xf6cdbc, 0xfb9b93, 0x30131d, 0xf4d4a8)
            case .moon: colors = (0x111828, 0x263555, 0xfff9f2, 0xcad8ff, 0xabbfff, 0x161e3c, 0xffd396)
            case .snow: colors = (0xfffbf6, 0xf7e4de, 0x411b26, 0x894339, 0xaa2832, 0xfffbef, 0xb84930)
            case .studio: colors = (0xf9f5eb, 0xddd7ca, 0x321f1c, 0x754432, 0x752b24, 0xfffae2, 0xa9401f)
            default: colors = (0x190f19, 0x601926, 0xfff8ef, 0xfbc398, 0xffc17a, 0x511923, 0xffc878)
            }
        case .bamboo: colors = (0xf6f6e8, 0xd7e8db, 0x132f2c, 0x336555, 0x125445, 0xffffef, 0x317661)
        case .ocean: colors = (0xf9fcfd, 0xcfeef3, 0x082d48, 0x166088, 0x006698, 0xffffff, 0x08719b)
        case .sakura: colors = (0xfff9f6, 0xffe4e9, 0x522034, 0x914160, 0xac345c, 0xfff9fb, 0xb64169)
        case .twilight: colors = (0x0f1233, 0x302559, 0xfbf6ff, 0xd2c4ff, 0xc3b3ff, 0x21123b, 0xffd793)
        }
        background = rgb(colors.0)
        end = rgb(colors.1)
        text = rgb(colors.2)
        secondary = rgb(colors.3)
        highlight = rgb(colors.4)
        selected = rgb(colors.5)
        accent = rgb(colors.6)
    }
}

extension NSColor {
    static func imeRGB(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    var imeRGB: Int {
        let rgb = usingColorSpace(.sRGB) ?? .black
        func channel(_ c: CGFloat) -> Int { Int((min(1, max(0, c)) * 255).rounded()) }
        return channel(rgb.redComponent) << 16 | channel(rgb.greenComponent) << 8 | channel(rgb.blueComponent)
    }

    private var imeLuminance: CGFloat {
        let rgb = usingColorSpace(.sRGB) ?? .black
        func linear(_ c: CGFloat) -> CGFloat { c < 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }

    func imeContrast(_ other: NSColor) -> CGFloat {
        let a = imeLuminance, b = other.imeLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    var imeInk: NSColor { imeLuminance > 0.179 ? .imeRGB(0) : .imeRGB(0xffffff) }

    func imeMix(_ color: NSColor, _ fraction: CGFloat) -> NSColor {
        blended(withFraction: fraction, of: color)?.usingColorSpace(.sRGB) ?? self
    }
}

extension IMEPalette {
    init(_ style: IMEAppearance, dark: Bool) {
        let options = style.artOptions
        let base = IMEPalette(style.skin, style.changli)
        guard options.tone != .original else { self = base; return }
        let night = options.tone == .dark || (options.tone != .light && dark)
        let pair = night ? options.night : options.day
        let seed = options.sampledColor.map(NSColor.imeRGB) ?? base.accent
        let paper: NSColor = night ? .imeRGB(0x0d1019) : .imeRGB(0xfffefc)
        let custom = pair.background.map(NSColor.imeRGB)
        let ground = custom ?? paper.imeMix(seed, night ? 0.13 : 0.065)
        let ink = ground.imeInk
        let tint = pair.highlight.map(NSColor.imeRGB)
            ?? seed.imeMix(ink, night ? 0.43 : 0.32)
        // For arbitrary user colors, a solid ground and black/white ink keep
        // even a mid-grey at AA contrast. Accent hues stay in the image gutter.
        let edge = ground.imeMix(seed, 0.16)
        let secondaryInk = ink.imeMix(seed, 0.30)
        let gradient = edge.imeContrast(ink) > 7 ? edge : ground
        let subtle = min(secondaryInk.imeContrast(ground), secondaryInk.imeContrast(gradient)) > 5
            ? secondaryInk : ink
        let fill = tint.imeContrast(ground) > 1.8 ? tint : tint.imeMix(ink, 0.53)
        self.init(background: ground, end: gradient, text: ink, secondary: subtle,
                  highlight: fill, selected: fill.imeInk, accent: tint)
    }
}

/// Import only one correctly oriented, bounded frame. The app keeps a fresh
/// PNG with no camera metadata or path, and never sends it to a service.
struct IMEPhoto: Sendable {
    let id = UUID()
    let data: Data
    let color: Int

    static func url(_ id: UUID) -> URL {
        IMEPreferences.root.appendingPathComponent("Artwork", isDirectory: true)
            .appendingPathComponent("photo-" + id.uuidString + ".png")
    }

    func save() throws {
        let url = Self.url(id)
        try IMEPreferences.makeDirectory(url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
    }

    static func read(_ url: URL) throws -> Self {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard url.isFileURL, info.isRegularFile == true, let size = info.fileSize, size <= 48 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        return Self(data: output as Data, color: sample(cg))
    }

    // Vote for the dominant saturated hue instead of averaging complementary
    // colors into grey. Discard transparent pixels, paper whites and shadows.
    static func sample(_ source: CGImage) -> Int {
        let n = 40
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                    CGBitmapInfo.byteOrder32Big.rawValue),
              let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return 0x5878a3 }
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: n, height: n))
        var votes = [Double](repeating: 0, count: 12)
        var sums = [(Double, Double, Double)](repeating: (0, 0, 0), count: votes.count)
        for i in stride(from: 0, to: n * n * 4, by: 4) where data[i + 3] > 175 {
            let r = Double(data[i]), g = Double(data[i + 1]), b = Double(data[i + 2])
            let maxChannel = max(r, g, b), chroma = maxChannel - min(r, g, b)
            guard chroma > 18, maxChannel > 58 else { continue }
            let hue = maxChannel == r ? (g - b) / chroma
                : (maxChannel == g ? 2 + (b - r) / chroma : 4 + (r - g) / chroma)
            let bucket = (Int((hue * 2).rounded()) + 12) % 12
            votes[bucket] += chroma
            sums[bucket].0 += r * chroma
            sums[bucket].1 += g * chroma
            sums[bucket].2 += b * chroma
        }
        guard let best = votes.indices.max(by: { votes[$0] < votes[$1] }),
              votes[best] > 0 else { return 0x64748b }
        let (r, g, b) = sums[best]
        let count = votes[best]
        return Int(r / count) << 16 | Int(g / count) << 8 | Int(b / count)
    }
}

/// Only the settings app loads large images. The separate input method
/// decodes a bounded thumbnail once and reuses it across compositions.
@MainActor
struct IMEArtwork {
    enum Placement { case banner, tile, panel }
    let skin: IMESkin
    let variant: IMEChangli

    let options: IMEArtOptions

    init(_ style: IMEAppearance) {
        self.init(style.skin, style.changli, options: style.artOptions)
    }

    init(_ skin: IMESkin, _ variant: IMEChangli, options: IMEArtOptions = IMEArtOptions()) {
        self.options = options
        self.skin = skin
        self.variant = variant
    }

    private static let bundled: URL = {
        #if IME_TESTS
        return URL(fileURLWithPath: "Resources/InputMethod/Artwork", isDirectory: true)
        #else
        let embedded = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TactoraIME.app/Contents/Resources/Artwork")
        if FileManager.default.fileExists(atPath: embedded.path) { return embedded }
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Artwork")
        #endif
    }()

    private static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    // Staged photos only exist in the settings process until Apply is clicked.
    static var drafts: [UUID: NSImage] = [:]

    private var url: URL {
        if let photo = options.photo { return IMEPhoto.url(photo) }
        let name: String
        switch skin {
        case .changli:
            if let file = variant.officialFile {
                return IMEPreferences.root.appendingPathComponent("Artwork").appendingPathComponent(file)
            }
            name = "Changli" + variant.rawValue.capitalized
        case .system: name = "Glass"
        default: name = skin.rawValue.capitalized
        }
        return Self.bundled.appendingPathComponent(name + ".png")
    }

    func image(for placement: Placement) -> NSImage? {
        if let photo = options.photo, let draft = Self.drafts[photo] { return draft }
        let original = options.photo == nil && skin == .changli && variant.officialFile != nil
        let limit = original ? 1400 : (placement == .banner ? 1440 : 600)
        let key = "\(url.path)@\(limit)" as NSString
        if let image = Self.images.object(forKey: key) { return image }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: limit
              ] as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        Self.images.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height)
        return image
    }

    // All surfaces are flipped. Keep the eyes visible even when the aspect
    // ratio changes from a tall candidate grid to a wide single-row strip.
    func draw(in rect: NSRect, placement: Placement) {
        guard let image = image(for: placement) else {
            if options.photo != nil {
                IMEArtwork(skin, variant).draw(in: rect, placement: placement)
            } else if skin == .changli && variant.officialFile != nil {
                IMEArtwork(.changli, .flame).draw(in: rect, placement: placement)
            }
            return
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        rect.clip()
        NSGraphicsContext.current?.imageInterpolation = .high
        let banner = placement == .banner
        let panel = placement == .panel
        let portrait = skin == .changli && variant == .portrait
        let studio = skin == .changli && variant == .studio
        if portrait && options.photo == nil {
            IMEArtwork(.changli, .flame, options: options).drawPhoenix(in: rect, placement: placement)
        }
        let iw = image.size.width, ih = image.size.height
        var focus = NSPoint(x: 0.69, y: 0.48)
        var relativeHeight: CGFloat = 1
        if options.photo != nil {
            focus = NSPoint(x: 0.50, y: 0.50)
        } else if skin == .changli && variant == .ink {
            focus = NSPoint(x: 0.559, y: 0.176)
            relativeHeight = banner ? 3.4 : (panel && rect.width > rect.height * 2.5 ? 6.1 : 5.2)
        } else if portrait {
            focus = NSPoint(x: 0.515, y: 0.103)
            relativeHeight = banner ? 3.65 : (panel && rect.width > rect.height * 2.5 ? 7.65 : 5.65)
        } else if studio {
            focus = NSPoint(x: 0.50, y: 0.177)
            relativeHeight = banner ? 2.8 : (panel && rect.width > rect.height * 2.5 ? 5.55 : 4.85)
        } else if skin == .changli {
            focus.x = variant == .moon ? 0.71 : 0.65
        }
        let zoom = panel ? CGFloat(options.zoom) / 100 : 1
        let w = max(rect.width, rect.height * iw / ih, max(rect.width, rect.height * relativeHeight * iw / ih) * zoom)
        let h = w * ih / iw
        let targetX: CGFloat = banner ? 0.70 : (panel ? 0.66 : 0.61)
        func origin(_ length: CGFloat, _ crop: CGFloat, _ center: CGFloat, _ shift: Int) -> CGFloat {
            let clamped = min(0, max(length - crop, center))
            guard panel else { return clamped }
            let bound: CGFloat = shift < 0 ? length - crop : 0
            return clamped + (bound - clamped) * abs(CGFloat(shift) / 100)
        }
        let left = origin(rect.width, w, rect.width * targetX - w * focus.x, options.horizontal)
        let top = origin(rect.height, h, rect.height * 0.48 - h * focus.y, options.vertical)
        image.draw(in: NSRect(x: rect.minX + left, y: rect.minY + top, width: w, height: h),
                   from: .zero, operation: .sourceOver, fraction: panel ? CGFloat(options.opacity) / 100 : 1,
                   respectFlipped: true, hints: nil)
    }

    private func drawPhoenix(in rect: NSRect, placement: Placement) {
        guard let phoenix = image(for: placement) else { return }
        let size = phoenix.size
        let width = size.width * 0.42
        let height = min(size.height, width * rect.height / rect.width)
        phoenix.draw(in: rect, from: NSRect(x: 0, y: (size.height - height) * 0.62, width: width, height: height),
                     operation: .sourceOver, fraction: 0.52 * (placement == .panel ? CGFloat(options.opacity) / 100 : 1), respectFlipped: true, hints: nil)
    }

    /// Draw just inside the feathered transition to the artwork.
    func drawDetail(in area: NSRect, color: NSColor) {
        guard area.width > 32, skin != .system, options.photo == nil else { return }
        let length = min(area.width, 184)
        let x = area.maxX - length
        func point(_ t: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: x + t * length, y: area.midY + y)
        }
        func petal(_ center: NSPoint, _ size: CGFloat, _ angle: CGFloat) {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: -size, y: 0))
            path.curve(to: NSPoint(x: size, y: 0), controlPoint1: NSPoint(x: 0, y: -size * 0.7),
                       controlPoint2: NSPoint(x: size, y: -size * 0.55))
            path.curve(to: NSPoint(x: -size, y: 0), controlPoint1: NSPoint(x: size, y: size * 0.4),
                       controlPoint2: NSPoint(x: 0, y: size * 0.6))
            var transform = AffineTransform()
            transform.translate(x: center.x, y: center.y)
            transform.rotate(byDegrees: angle)
            path.transform(using: transform)
            path.fill()
        }
        color.withAlphaComponent(0.36).setFill()
        color.withAlphaComponent(0.22).setStroke()
        switch skin {
        case .system: break
        case .ocean, .changli:
            for i in 0..<3 {
                let offset = CGFloat(i) * 3
                let wave = NSBezierPath()
                wave.move(to: point(0.04 * CGFloat(i), 5 + offset))
                wave.curve(to: point(1, -7 + offset), controlPoint1: point(0.4, -18 + offset),
                           controlPoint2: point(0.6, 20 - offset))
                wave.lineWidth = 0.55
                wave.stroke()
            }
            if skin == .changli {
                petal(point(0.33, -4), 4, -28)
                petal(point(0.74, 4), 5, -14)
                petal(point(0.84, -5), 2, -40)
            }
        case .bamboo, .sakura:
            let bamboo = skin == .bamboo
            for i in 0..<3 {
                let center = point(0.24 + CGFloat(i) * 0.31, i == 1 ? 4 : -4)
                petal(center, bamboo ? 7 : 4, i == 1 ? 26 : -30)
                petal(NSPoint(x: center.x + 10, y: center.y + (i == 1 ? -6 : 6)), bamboo ? 5 : 3, 17)
            }
        case .twilight:
            let stars = [point(0.16, 3), point(0.32, -5), point(0.59, 5), point(0.68, -1), point(0.88, -6)]
            let line = NSBezierPath()
            line.move(to: stars[0])
            for star in stars {
                line.line(to: star)
                NSBezierPath(ovalIn: NSRect(x: star.x - 1.5, y: star.y - 1.5, width: 3, height: 3)).fill()
            }
            line.lineWidth = 0.5
            line.stroke()
        }
    }
}

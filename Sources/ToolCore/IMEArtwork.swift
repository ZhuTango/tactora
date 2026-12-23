import AppKit
import ImageIO

extension IMEChangli {
    var officialFile: String? {
        switch self {
        case .portrait: return "changli-498d3608.png"
        case .studio: return "changli-72d264b6.png"
        default: return nil
        }
    }
}

struct IMEPalette {
    let background, end, text, secondary, highlight, selected, accent: NSColor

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

/// Only the settings app loads large images. The separate input method
/// decodes a bounded thumbnail once and reuses it across compositions.
@MainActor
struct IMEArtwork {
    enum Placement { case banner, tile, panel }
    let skin: IMESkin
    let variant: IMEChangli

    init(_ skin: IMESkin, _ variant: IMEChangli) {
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

    private var url: URL {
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
        let original = skin == .changli && variant.officialFile != nil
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
            if skin == .changli && variant.officialFile != nil {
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
        if portrait {
            IMEArtwork(.changli, .flame).drawPhoenix(in: rect, placement: placement)
        }
        let iw = image.size.width, ih = image.size.height
        var focus = NSPoint(x: 0.69, y: 0.48)
        var relativeHeight: CGFloat = 1
        if portrait {
            focus = NSPoint(x: 0.515, y: 0.103)
            relativeHeight = banner ? 3.65 : (panel && rect.width > rect.height * 2.5 ? 6.65 : 5.65)
        } else if studio {
            focus = NSPoint(x: 0.50, y: 0.177)
            relativeHeight = banner ? 2.8 : (panel && rect.width > rect.height * 2.5 ? 5.55 : 4.85)
        } else if skin == .changli {
            focus.x = variant == .moon ? 0.71 : 0.65
        }
        let w = max(rect.width, rect.height * relativeHeight * iw / ih)
        let h = w * ih / iw
        let targetX: CGFloat = banner ? 0.70 : (panel ? 0.66 : 0.61)
        let left = min(0, max(rect.width - w, rect.width * targetX - w * focus.x))
        let top = min(0, max(rect.height - h, rect.height * 0.48 - h * focus.y))
        image.draw(in: NSRect(x: rect.minX + left, y: rect.minY + top, width: w, height: h),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func drawPhoenix(in rect: NSRect, placement: Placement) {
        guard let phoenix = image(for: placement) else { return }
        let size = phoenix.size
        let width = size.width * 0.42
        let height = min(size.height, width * rect.height / rect.width)
        phoenix.draw(in: rect, from: NSRect(x: 0, y: (size.height - height) * 0.62, width: width, height: height),
                     operation: .sourceOver, fraction: 0.52, respectFlipped: true, hints: nil)
    }

    /// Draw just inside the feathered transition to the artwork.
    func drawDetail(in area: NSRect, color: NSColor) {
        guard area.width > 32, skin != .system else { return }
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

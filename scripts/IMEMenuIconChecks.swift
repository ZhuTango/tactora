import CoreGraphics
import Foundation

let data = try Data(contentsOf: URL(fileURLWithPath: "Resources/InputMethod/Info.plist"))
let info = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
let component = info["ComponentInputModeDict"] as! [String: Any]
let modes = component["tsInputModeListKey"] as! [String: [String: Any]]
let pinyin = "local.tango.macbglive.inputmethod.Tactora.pinyin"
let name = "方寸拼音"
let bundleKeys = ["CFBundleName", "CFBundleDisplayName"]
precondition(modes[pinyin]?["TISInputSourceID"] as? String == pinyin)
precondition(bundleKeys.allSatisfy { info[$0] as? String == name }, "Unexpected fallback input source name")
for language in ["en", "zh-Hans"] {
    let file = URL(fileURLWithPath: "Resources/InputMethod/\(language).lproj/InfoPlist.strings")
    let strings = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as! [String: String]
    for key in bundleKeys + [pinyin] {
        precondition(strings[key] == name, "Unexpected \(language) input source name for \(key)")
    }
}
print("PASS: stable 方寸拼音 input source ID and name in English, Simplified Chinese and fallback metadata")
let icon = info["tsInputMethodIconFileKey"] as! String
precondition(info["TISIconIsTemplate"] as? Bool == true && !modes.isEmpty)
for mode in modes.values {
    precondition(mode["TISIconIsTemplate"] as? Bool == true)
    for key in ["tsInputModeMenuIconFileKey", "tsInputModeAlternateMenuIconFileKey", "tsInputModePaletteIconFileKey"] {
        precondition(mode[key] as? String == icon, "Mismatched icon for \(key)")
    }
}

let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(icon)
guard let pdf = CGPDFDocument(url as CFURL), pdf.numberOfPages == 1, let page = pdf.page(at: 1) else {
    fatalError("Missing or invalid input menu PDF: \(icon)")
}
precondition(page.getBoxRect(.mediaBox) == CGRect(x: 0, y: 0, width: 16, height: 16))
for scale in [1, 2] {
    let size = 16 * scale
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 2,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    defer { withExtendedLifetime(context) {} }
    context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    context.clear(page.getBoxRect(.mediaBox))
    context.drawPDFPage(page)
    let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
    var ink = 0
    for i in 0..<(size * size) {
        let alpha = Int(bytes[2 * i + 1])
        ink += alpha
        precondition(bytes[2 * i] == 0, "Expected black template strokes")
        let x = i % size, y = i / size
        if x == 0 || x == size - 1 || y == 0 || y == size - 1 {
            // Allow subpixel antialiasing but no solid strokes against the edge.
            precondition(alpha < 192, "Input menu icon clipped at \(scale)x")
        }
    }
    let coverage = Double(ink) / Double(255 * size * size)
    precondition((0.15...0.5).contains(coverage), "Check glyph and transparent background at \(scale)x")
}
print("PASS: input menu template metadata and transparent 16 pt PDF at 1x and 2x")

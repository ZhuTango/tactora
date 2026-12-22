import AppKit

// Use a template image with a transparent background for both menu bar appearances.
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for scale in [1, 2] {
    let size = 18 * scale
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: 18, height: 18)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let icon = NSBezierPath(roundedRect: NSRect(x: 1, y: 1, width: 16, height: 16), xRadius: 4, yRadius: 4)
    NSColor.black.setStroke()
    icon.lineWidth = 1.3
    icon.stroke()
    let text = NSAttributedString(string: "方", attributes: [
        .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
        .foregroundColor: NSColor.black
    ])
    text.draw(at: NSPoint(x: (18 - text.size().width) / 2, y: (18 - text.size().height) / 2))
    NSGraphicsContext.restoreGraphicsState()
    let name = scale == 1 ? "MenuIcon.png" : "MenuIcon@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name))
}

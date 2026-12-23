import Foundation
import CoreGraphics

// Keep the menu glyph independent of font fallback and line metrics. The only
// opaque area of this template is the four strokes of 方, in a 16 pt square.
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let url = directory.appendingPathComponent("FangTemplate.pdf")
var page = CGRect(x: 0, y: 0, width: 16, height: 16)
guard let context = CGContext(url as CFURL, mediaBox: &page, nil) else {
    throw CocoaError(.fileWriteUnknown)
}
context.beginPDFPage(nil)
context.translateBy(x: 0, y: page.height)
context.scaleBy(x: 1, y: -1)
context.setStrokeColor(gray: 0, alpha: 1)
context.setLineWidth(2)
context.setLineCap(.round)
context.setLineJoin(.round)

// Leave daylight under the dot; align the long bar to whole pixels at 1×.
context.move(to: CGPoint(x: 7.35, y: 1.52))
context.addLine(to: CGPoint(x: 8.65, y: 2.12))
context.move(to: CGPoint(x: 2, y: 5))
context.addLine(to: CGPoint(x: 14, y: 5))

// A sweeping left stroke balances the shorter, gently upturned hook.
context.move(to: CGPoint(x: 6.5, y: 5))
context.addCurve(to: CGPoint(x: 2.2, y: 14.1),
                 control1: CGPoint(x: 6.2, y: 9.4), control2: CGPoint(x: 5.35, y: 11.85))
context.move(to: CGPoint(x: 6.1, y: 8.75))
context.addLine(to: CGPoint(x: 11.8, y: 8.75))
context.addCurve(to: CGPoint(x: 12.9, y: 10.1),
                 control1: CGPoint(x: 12.65, y: 8.75), control2: CGPoint(x: 13.05, y: 9.2))
context.addLine(to: CGPoint(x: 12.5, y: 12.35))
context.addCurve(to: CGPoint(x: 9.85, y: 14.15),
                 control1: CGPoint(x: 12.2, y: 14.05), control2: CGPoint(x: 11.5, y: 14.35))
context.addLine(to: CGPoint(x: 8.55, y: 14))
context.strokePath()
context.endPDFPage()
context.closePDF()

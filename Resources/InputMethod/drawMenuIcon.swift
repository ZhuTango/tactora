import Foundation
import CoreGraphics

// A large-seal 方 drawn for the input menu. Use a transparent 16 pt page so
// its outline and bearings are independent of installed fonts and display scale.
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let url = directory.appendingPathComponent("FangBronzeTemplate.pdf")
var page = CGRect(x: 0, y: 0, width: 16, height: 16)
guard let context = CGContext(url as CFURL, mediaBox: &page, nil) else {
    throw CocoaError(.fileWriteUnknown)
}
context.beginPDFPage(nil)
context.translateBy(x: 0, y: page.height)
context.scaleBy(x: 1, y: -1)
context.setStrokeColor(gray: 0, alpha: 1)
context.setLineWidth(1.9)
context.setLineCap(.round)

// The short crown and the turned ends of the crossbar distinguish this
// bronze-inscription form from modern 方 even at 1×.
context.move(to: CGPoint(x: 5, y: 2))
context.addCurve(to: CGPoint(x: 11.1, y: 1.55),
                 control1: CGPoint(x: 6.85, y: 2), control2: CGPoint(x: 9.25, y: 1.95))
context.move(to: CGPoint(x: 2, y: 5.4))
context.addCurve(to: CGPoint(x: 14, y: 5.4),
                 control1: CGPoint(x: 5.5, y: 6.2), control2: CGPoint(x: 10.5, y: 6.2))
for x: CGFloat in [2, 14] {
    context.move(to: CGPoint(x: x, y: 4.35))
    context.addLine(to: CGPoint(x: x, y: 6.45))
}

// Open up the two sweeps of the 刀 component to preserve the gap at 16 px.
context.move(to: CGPoint(x: 7.7, y: 1.95))
context.addCurve(to: CGPoint(x: 10.4, y: 9.9),
                 control1: CGPoint(x: 7.9, y: 5.5), control2: CGPoint(x: 10.4, y: 7.2))
context.addCurve(to: CGPoint(x: 5.85, y: 14.3),
                 control1: CGPoint(x: 10.4, y: 12.4), control2: CGPoint(x: 8.45, y: 13.5))
context.move(to: CGPoint(x: 9.45, y: 6.6))
context.addCurve(to: CGPoint(x: 3.1, y: 11.05),
                 control1: CGPoint(x: 9.3, y: 8.5), control2: CGPoint(x: 6.75, y: 10.25))
context.strokePath()
context.endPDFPage()
context.closePDF()

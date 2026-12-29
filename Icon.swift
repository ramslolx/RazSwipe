import AppKit
import CoreText

for dark in [false, true] {
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8,
    bytesPerRow: 4096, space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let canvas = CGRect(x: 0, y: 0, width: 1024, height: 1024)
ctx.setFillColor(gray: dark ? 0.045 : 0.975, alpha: 1)
ctx.fill(canvas)
ctx.translateBy(x: 512, y: 512)
for i in 0..<8 {
    ctx.saveGState()
    ctx.rotate(by: CGFloat(i) * .pi / 4)
    let petal = CGPath(roundedRect: CGRect(x: -137, y: 48, width: 274, height: 399),
        cornerWidth: 137, cornerHeight: 137, transform: nil)
    ctx.addPath(petal)
    ctx.clip()
    let base: CGFloat = 0.46 + 0.45 * (1 + cos(CGFloat(i) * .pi / 4 - 0.6)) / 2
    let gray: CGFloat = dark ? base : 1.16 - base
    let colors = [CGColor(gray: gray * 0.48, alpha: 1), CGColor(gray: gray, alpha: 1)]
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: -90, y: 120), end: CGPoint(x: 65, y: 445), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.addPath(petal)
    ctx.setStrokeColor(gray: 1, alpha: 0.55)
    ctx.setLineWidth(9)
    ctx.strokePath()
    ctx.restoreGState()
}
ctx.setFillColor(gray: dark ? 0.04 : 1, alpha: 1)
ctx.fillEllipse(in: CGRect(x: -249, y: -249, width: 498, height: 498))
ctx.rotate(by: .pi / 20)
let font = CTFontCreateWithName("HelveticaNeue-BoldItalic" as CFString, 246, nil)
let label = NSAttributedString(string: "RS", attributes: [.font: font, .foregroundColor: dark ? NSColor.white : NSColor.black, .kern: -13])
let line = CTLineCreateWithAttributedString(label)
let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
ctx.textPosition = CGPoint(x: -bounds.midX, y: -bounds.midY)
CTLineDraw(line, ctx)
let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dark ? "RS-dark.png" : "RS.png"))
}

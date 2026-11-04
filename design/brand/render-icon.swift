import AppKit
import Foundation

// Native rendering of the ZiVoice vector studies. No external packages.
let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let ink = CGColor(red: 41/255, green: 42/255, blue: 37/255, alpha: 1)
let brandZ = CommandLine.arguments.contains("--z")
let fusedZ = CommandLine.arguments.contains("--fused")
let sketchZ = CommandLine.arguments.contains("--sketch")

func drawMark(_ context: CGContext) {
    context.setStrokeColor(ink)
    context.setLineWidth(5)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    if sketchZ {
        context.setLineWidth(2.5)
        context.move(to: CGPoint(x: 33, y: 40))
        context.addLine(to: CGPoint(x: 33, y: 31))
        context.addCurve(to: CGPoint(x: 50, y: 14), control1: CGPoint(x: 33, y: 21.6), control2: CGPoint(x: 40.6, y: 14))
        context.addCurve(to: CGPoint(x: 67, y: 31), control1: CGPoint(x: 59.4, y: 14), control2: CGPoint(x: 67, y: 21.6))
        context.addLine(to: CGPoint(x: 67, y: 40))
        context.strokePath()
        context.move(to: CGPoint(x: 42, y: 36))
        context.addLine(to: CGPoint(x: 58, y: 36))
        context.addLine(to: CGPoint(x: 40, y: 57))
        context.addLine(to: CGPoint(x: 59, y: 57))
        context.strokePath()
        context.move(to: CGPoint(x: 27, y: 44))
        context.addLine(to: CGPoint(x: 27, y: 54))
        context.addCurve(to: CGPoint(x: 50, y: 76), control1: CGPoint(x: 27, y: 67), control2: CGPoint(x: 37, y: 76))
        context.addCurve(to: CGPoint(x: 73, y: 54), control1: CGPoint(x: 63, y: 76), control2: CGPoint(x: 73, y: 67))
        context.addLine(to: CGPoint(x: 73, y: 44))
        context.strokePath()
        context.move(to: CGPoint(x: 50, y: 76))
        context.addLine(to: CGPoint(x: 50, y: 89))
        context.move(to: CGPoint(x: 40, y: 89))
        context.addLine(to: CGPoint(x: 60, y: 89))
        context.strokePath()
        return
    }
    if fusedZ {
        context.move(to: CGPoint(x: 29, y: 25))
        context.addLine(to: CGPoint(x: 69, y: 25))
        context.addLine(to: CGPoint(x: 31, y: 63))
        context.addCurve(to: CGPoint(x: 50, y: 74), control1: CGPoint(x: 35, y: 70), control2: CGPoint(x: 42, y: 74))
        context.addCurve(to: CGPoint(x: 73, y: 51), control1: CGPoint(x: 63, y: 74), control2: CGPoint(x: 73, y: 64))
        context.addLine(to: CGPoint(x: 73, y: 43))
        context.strokePath()
        context.move(to: CGPoint(x: 50, y: 74))
        context.addLine(to: CGPoint(x: 50, y: 84))
        context.strokePath()
        return
    }
    if brandZ {
        context.move(to: CGPoint(x: 35, y: 24))
        context.addLine(to: CGPoint(x: 65, y: 24))
        context.addLine(to: CGPoint(x: 35, y: 54))
        context.addLine(to: CGPoint(x: 65, y: 54))
        context.strokePath()
        context.move(to: CGPoint(x: 23, y: 43))
        context.addLine(to: CGPoint(x: 23, y: 48))
        context.addCurve(to: CGPoint(x: 50, y: 76), control1: CGPoint(x: 23, y: 64), control2: CGPoint(x: 35, y: 76))
        context.addCurve(to: CGPoint(x: 77, y: 48), control1: CGPoint(x: 65, y: 76), control2: CGPoint(x: 77, y: 64))
        context.addLine(to: CGPoint(x: 77, y: 43))
        context.strokePath()
        context.move(to: CGPoint(x: 50, y: 76))
        context.addLine(to: CGPoint(x: 50, y: 86))
        context.strokePath()
        return
    }
    context.move(to: CGPoint(x: 59, y: 34))
    context.addLine(to: CGPoint(x: 59, y: 44))
    context.addCurve(to: CGPoint(x: 50, y: 53), control1: CGPoint(x: 59, y: 49), control2: CGPoint(x: 55, y: 53))
    context.addCurve(to: CGPoint(x: 41, y: 44), control1: CGPoint(x: 45, y: 53), control2: CGPoint(x: 41, y: 49))
    context.addLine(to: CGPoint(x: 41, y: 27))
    context.addCurve(to: CGPoint(x: 50, y: 18), control1: CGPoint(x: 41, y: 22), control2: CGPoint(x: 45, y: 18))
    context.addCurve(to: CGPoint(x: 58, y: 23), control1: CGPoint(x: 53, y: 18), control2: CGPoint(x: 56, y: 20))
    context.strokePath()
    context.move(to: CGPoint(x: 29, y: 43))
    context.addLine(to: CGPoint(x: 29, y: 45))
    context.addCurve(to: CGPoint(x: 50, y: 66), control1: CGPoint(x: 29, y: 57), control2: CGPoint(x: 38, y: 66))
    context.addCurve(to: CGPoint(x: 71, y: 45), control1: CGPoint(x: 62, y: 66), control2: CGPoint(x: 71, y: 57))
    context.addLine(to: CGPoint(x: 71, y: 40))
    context.strokePath()
    context.move(to: CGPoint(x: 50, y: 66))
    context.addLine(to: CGPoint(x: 50, y: 81))
    context.strokePath()
}

func render(size: Int, preview: Bool, name: String) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
    let context = graphics.cgContext
    context.clear(CGRect(x: 0, y: 0, width: size, height: size))
    if preview {
        context.setFillColor(CGColor(red: 242/255, green: 238/255, blue: 229/255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
    }
    context.translateBy(x: 0, y: CGFloat(size))
    context.scaleBy(x: CGFloat(size) / 100, y: -CGFloat(size) / 100)
    if preview {
        context.translateBy(x: 15, y: 15)
        context.scaleBy(x: 0.7, y: 0.7)
    }
    drawMark(context)
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "ZiVoiceIcon", code: 1)
    }
    try png.write(to: output.appendingPathComponent(name), options: .atomic)
}

let basename = sketchZ ? "zivoice-z-v6" : (fusedZ ? "zivoice-z-v3" : (brandZ ? "zivoice-z-v2" : "zivoice-line-v1"))
try render(size: 1024, preview: false, name: "\(basename).png")
try render(size: 600, preview: true, name: "\(basename)-preview.png")

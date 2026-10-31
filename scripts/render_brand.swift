import AppKit
import Foundation

// The approved SVG is the only geometry source. Supported commands: M, H, V, L, C.
final class Mark: NSObject, XMLParserDelegate {
    var paths: [CGPath] = []
    var width: CGFloat = 2.5
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if name == "g", let value = attributes["stroke-width"], let number = Double(value) { width = number }
        guard name == "path", let data = attributes["d"] else { return }
        let regex = try! NSRegularExpression(pattern: "[A-Za-z]|[-+]?(?:[0-9]*\\.)?[0-9]+")
        let tokens = regex.matches(in: data, range: NSRange(data.startIndex..., in: data)).map { String(data[Range($0.range, in: data)!]) }
        var index = 0
        let path = CGMutablePath()
        func number() -> CGFloat {
            precondition(index < tokens.count && Double(tokens[index]) != nil, "Invalid SVG coordinates")
            defer { index += 1 }; return CGFloat(Double(tokens[index])!)
        }
        while index < tokens.count {
            let command = tokens[index]; index += 1
            switch command {
            case "M": path.move(to: CGPoint(x: number(), y: number()))
            case "L": path.addLine(to: CGPoint(x: number(), y: number()))
            case "H": path.addLine(to: CGPoint(x: number(), y: path.currentPoint.y))
            case "V": path.addLine(to: CGPoint(x: path.currentPoint.x, y: number()))
            case "C":
                let a = CGPoint(x: number(), y: number()), b = CGPoint(x: number(), y: number()), c = CGPoint(x: number(), y: number())
                path.addCurve(to: c, control1: a, control2: b)
            default: preconditionFailure("Unsupported SVG command: \(command)")
            }
        }
        paths.append(path)
    }
    func draw(_ context: CGContext, template: Bool = false) {
        context.setStrokeColor(template ? CGColor(gray: 0, alpha: 1) : CGColor(red: 41/255, green: 42/255, blue: 37/255, alpha: 1))
        // Optical adjustment only for a 20pt menu glyph; the paths stay identical.
        context.setLineWidth(template ? 4 : width)
        context.setLineCap(.round); context.setLineJoin(.round)
        for path in paths { context.addPath(path); context.strokePath() }
    }
}

precondition(CommandLine.arguments.count == 3, "Usage: render_brand.swift source.svg output-directory")
let source = URL(fileURLWithPath: CommandLine.arguments[1]), out = URL(fileURLWithPath: CommandLine.arguments[2])
let parser = XMLParser(contentsOf: source)!, mark = Mark()
parser.delegate = mark
precondition(parser.parse() && mark.paths.count == 4, "Invalid brand SVG")
try FileManager.default.createDirectory(at: out.appendingPathComponent("ZiVoice.iconset"), withIntermediateDirectories: true)

func png(_ size: Int, name: String, paperPreview: Bool = false) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
    let full = CGRect(x: 0, y: 0, width: size, height: size)
    context.clear(full)
    context.setFillColor(CGColor(red: 242/255, green: 238/255, blue: 229/255, alpha: 1))
    let inset = CGFloat(size) * 100/1024
    let tile = full.insetBy(dx: inset, dy: inset)
    context.addPath(CGPath(roundedRect: tile, cornerWidth: CGFloat(size)*0.18, cornerHeight: CGFloat(size)*0.18, transform: nil))
    context.fillPath()
    context.translateBy(x: CGFloat(size)*0.5, y: CGFloat(size)*0.5)
    context.scaleBy(x: CGFloat(size)*0.0085, y: -CGFloat(size)*0.0085)
    context.translateBy(x: -50, y: -51.5)
    mark.draw(context)
    try bitmap.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
}
for size in [16,32,128,256,512] {
    try png(size, name: "ZiVoice.iconset/icon_\(size)x\(size).png")
    try png(size*2, name: "ZiVoice.iconset/icon_\(size)x\(size)@2x.png")
}
try png(1024, name: "ZiVoice-preview.png")
var box = CGRect(x: 0, y: 0, width: 54, height: 84)
let pdf = CGContext(out.appendingPathComponent("ZiVoiceMenu.pdf") as CFURL, mediaBox: &box, nil)!
pdf.beginPDFPage(nil)
pdf.translateBy(x: -23, y: 94); pdf.scaleBy(x: 1, y: -1)
mark.draw(pdf, template: true)
pdf.endPDFPage(); pdf.closePDF()

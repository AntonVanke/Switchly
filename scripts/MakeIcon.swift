import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    .appendingPathComponent("AppIcon.iconset", isDirectory: true)
let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Resources/ChatGPTMark.svg")
guard let mark = NSImage(contentsOf: source), let glyph = mark.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    throw CocoaError(.fileReadCorruptFile)
}
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func fill(_ shape: CGPath, in context: CGContext, top: UInt32, bottom: UInt32, shadow: CGFloat) {
    let scale = context.ctm.a
    let frame = shape.boundingBox
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -shadow * scale), blur: shadow * 2 * scale,
                      color: color(0x152c38, alpha: 0.28))
    context.setFillColor(color(bottom))
    context.addPath(shape)
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(shape)
    context.clip()
    let gradient = CGGradient(colorsSpace: rgb, colors: [color(top), color(bottom)] as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: CGPoint(x: frame.minX, y: frame.maxY),
                               end: CGPoint(x: frame.maxX, y: frame.minY), options: [])
    context.setStrokeColor(color(0xffffff, alpha: 0.48))
    context.setLineWidth(6)
    context.addPath(shape)
    context.strokePath()
    context.restoreGState()
}

func render(pixels: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
    let scale = CGFloat(pixels) / 1024
    context.scaleBy(x: scale, y: scale)
    context.interpolationQuality = .high
    let tile = CGPath(roundedRect: CGRect(x: 95, y: 100, width: 834, height: 824),
                      cornerWidth: 188, cornerHeight: 188, transform: nil)
    fill(tile, in: context, top: 0xffffff, bottom: 0xe8eff0, shadow: 12)
    context.draw(glyph, in: CGRect(x: 243, y: 357, width: 538, height: 538))

    let badge = CGPath(roundedRect: CGRect(x: 310, y: 133, width: 404, height: 195),
                       cornerWidth: 97.5, cornerHeight: 97.5, transform: nil)
    fill(badge, in: context, top: 0x11967f, bottom: 0x005a53, shadow: 6)
    context.setStrokeColor(color(0xffffff))
    context.setLineCap(.round)
    context.setLineJoin(.round)
    func line(_ points: [CGPoint]) {
        context.addLines(between: points)
        context.strokePath()
    }
    if pixels <= 32 {
        context.setLineWidth(37)
        line([CGPoint(x: 407, y: 230), CGPoint(x: 617, y: 230)])
        line([CGPoint(x: 449, y: 272), CGPoint(x: 407, y: 230), CGPoint(x: 449, y: 188)])
        line([CGPoint(x: 575, y: 272), CGPoint(x: 617, y: 230), CGPoint(x: 575, y: 188)])
    } else {
        context.setLineWidth(23)
        line([CGPoint(x: 398, y: 259), CGPoint(x: 611, y: 259)])
        line([CGPoint(x: 580, y: 290), CGPoint(x: 612, y: 259), CGPoint(x: 580, y: 228)])
        line([CGPoint(x: 626, y: 201), CGPoint(x: 413, y: 201)])
        line([CGPoint(x: 444, y: 232), CGPoint(x: 412, y: 201), CGPoint(x: 444, y: 170)])
    }
    guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    return data
}

try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 1 ? "" : "@2x"
        let file = output.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        try render(pixels: points * scale).write(to: file)
    }
}

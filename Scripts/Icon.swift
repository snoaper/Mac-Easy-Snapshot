import AppKit

// The app icon is drawn in sRGB at each target size. A cropped picture
// sits next to three thumbnail slots, matching the menu-bar glyph.
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
func gray(_ value: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: value, green: value, blue: value, alpha: alpha)
}

func render(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let compact = pixels <= 32
    let inset: CGFloat = compact ? 67 : 100
    let outer = NSRect(x: inset, y: inset, width: 1024 - inset * 2, height: 1024 - inset * 2)
    let base = NSBezierPath(roundedRect: outer, xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = .init(width: 0, height: -CGFloat(pixels) * 0.02)
    shadow.shadowBlurRadius = CGFloat(pixels) * 0.038
    shadow.shadowColor = gray(0, 0.32)
    shadow.set()
    gray(0.13).setFill()
    base.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: gray(0.27), ending: gray(0.075))!.draw(in: base, angle: -90)
    base.lineWidth = 5
    gray(0.47).setStroke()
    base.stroke()
    NSGraphicsContext.saveGraphicsState()
    context.cgContext.translateBy(x: compact ? -56 : 0, y: compact ? -56 : 0)
    context.cgContext.scaleBy(x: compact ? 1.11 : 1, y: compact ? 1.11 : 1)
    let border = NSBezierPath()
    for sx: CGFloat in [-1, 1] {
        for sy: CGFloat in [-1, 1] {
            let x = 432 + 197 * sx, y = 512 + 222 * sy
            border.move(to: NSPoint(x: x, y: y - 116 * sy))
            border.line(to: NSPoint(x: x, y: y - 64 * sy))
            border.curve(to: NSPoint(x: x - 64 * sx, y: y),
                         controlPoint1: NSPoint(x: x, y: y - 29 * sy), controlPoint2: NSPoint(x: x - 29 * sx, y: y))
            border.line(to: NSPoint(x: x - 114 * sx, y: y))
        }
    }
    border.lineCapStyle = .round
    border.lineWidth = compact ? 55 : 39
    gray(0.97).setStroke()
    border.stroke()
    let mountains = NSBezierPath()
    mountains.move(to: NSPoint(x: 302, y: 409))
    mountains.line(to: NSPoint(x: 397, y: 544))
    mountains.line(to: NSPoint(x: 453, y: 472))
    mountains.line(to: NSPoint(x: 493, y: 518))
    mountains.line(to: NSPoint(x: 563, y: 409))
    mountains.close()
    mountains.lineJoinStyle = .round
    mountains.lineWidth = compact ? 19 : 14
    gray(0.96).setFill()
    mountains.fill()
    mountains.stroke()
    if pixels > 16 {
        NSBezierPath(ovalIn: NSRect(x: 463, y: 562, width: 78, height: 78)).fill()
    }
    for i in 0...2 {
        gray([0.49, 0.72, 0.96][i]).setFill()
        let box = NSRect(x: 706, y: 272 + i * 172, width: 119, height: 136)
        NSBezierPath(roundedRect: box, xRadius: 29, yRadius: 29).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
        try render(points * scale).write(to: output.appendingPathComponent(name))
    }
}

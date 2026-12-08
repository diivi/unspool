// Draws the app icon (a dark rounded square with a spool unwinding into a written line) and writes an .icns.
// Usage: swift Scripts/make-icon.swift Resources/AppIcon.icns
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.icns"
/// `--ios out.png`: one 1024 px square, edge to edge and opaque (iOS rounds the corners itself).
let ios = CommandLine.arguments.contains("--ios")
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    // macOS icon grid: the shape sits inside ~80% of the canvas.
    let inset = ios ? 0 : s * 0.1
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let shape = ios ? NSBezierPath(rect: rect) : NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGradient(starting: NSColor(white: 0.16, alpha: 1), ending: NSColor(white: 0.07, alpha: 1))!.draw(in: shape, angle: -90)

    // One thread: a spiral that unwinds from the middle and runs out to the right as a written line,
    // ending at the caret.
    let w = rect.width, x0 = rect.minX, y0 = rect.minY
    let ink = NSColor(white: 0.93, alpha: 1)
    let c = NSPoint(x: x0 + w * 0.34, y: y0 + w * 0.54)
    let line = NSBezierPath()
    let turns: CGFloat = 2.25, r0 = w * 0.018, r1 = w * 0.15
    let steps = 240
    // Ends at the bottom of the spiral (angle -90°), heading right.
    let end = -CGFloat.pi / 2, start = end - turns * 2 * .pi
    for k in 0...steps {
        let t = CGFloat(k) / CGFloat(steps)
        let a = start + (end - start) * t
        let r = r0 + (r1 - r0) * t
        let p = NSPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
        if k == 0 { line.move(to: p) } else { line.line(to: p) }
    }
    // The loose end: a gentle wave out to the caret.
    line.curve(to: NSPoint(x: x0 + w * 0.6, y: y0 + w * 0.36),
               controlPoint1: NSPoint(x: c.x + w * 0.13, y: c.y - r1),
               controlPoint2: NSPoint(x: x0 + w * 0.5, y: y0 + w * 0.46))
    line.curve(to: NSPoint(x: x0 + w * 0.79, y: y0 + w * 0.42),
               controlPoint1: NSPoint(x: x0 + w * 0.68, y: y0 + w * 0.28),
               controlPoint2: NSPoint(x: x0 + w * 0.73, y: y0 + w * 0.42))
    line.lineWidth = w * 0.04
    line.lineCapStyle = .round
    line.lineJoinStyle = .round
    ink.setStroke()
    line.stroke()
    // The caret where the line stops.
    let caret = NSBezierPath(roundedRect: NSRect(x: x0 + w * 0.83, y: y0 + w * 0.34, width: w * 0.045, height: w * 0.16),
                             xRadius: w * 0.0225, yRadius: w * 0.0225)
    ink.withAlphaComponent(0.45).setFill()
    caret.fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

if ios {
    let file = CommandLine.arguments.last { $0.hasSuffix(".png") } ?? "AppIcon.png"
    try! render(1024).write(to: URL(fileURLWithPath: file))
    print("Wrote \(file)")
    exit(0)
}
for size in [16, 32, 128, 256, 512] {
    try! render(size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try! render(size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out]
try! p.run()
p.waitUntilExit()
print(p.terminationStatus == 0 ? "Wrote \(out)" : "iconutil failed")

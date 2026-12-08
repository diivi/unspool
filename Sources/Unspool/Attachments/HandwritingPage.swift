import AppKit
import PencilKit

/// Draws a handwriting page (made with Apple Pencil on iPad or iPhone) from its strokes, the
/// ".drawing" file beside the picture, in the window's light or dark look, with no paper: just
/// the ink on the note's background, the way the iPhone shows it.
///
/// PencilKit only reads the strokes here; Unspool draws them itself with Core Graphics. PencilKit's
/// own renderer took the Mac app from 34 MB to a 190 MB peak and kept ~16 MB after; reading the
/// strokes costs next to nothing. Pen, marker and pencil come out very close; textured inks
/// (pencil grain, watercolor, crayon) are drawn smooth.
@MainActor
enum HandwritingPage {
    static func drawingURL(for image: URL) -> URL {
        image.deletingPathExtension().appendingPathExtension("drawing")
    }

    static func isPage(_ image: URL) -> Bool {
        FileManager.default.fileExists(atPath: drawingURL(for: image).path)
    }

    /// The page's ink as a bitmap: `pageSize` points shown `width` points wide at `scale`
    /// pixels per point. nil if the strokes can't be read (the picture shows instead).
    static func ink(for image: URL, pageSize: CGSize, width: CGFloat, scale: CGFloat, dark: Bool) -> CGImage? {
        guard let data = try? Data(contentsOf: drawingURL(for: image)),
              let drawing = try? PKDrawing(data: data), !drawing.strokes.isEmpty else { return nil }
        let bounds = drawing.bounds
        // Pages from the first iPhone version were cut to just above their first stroke.
        let top = bounds.maxY > pageSize.height + 1 ? max(0, bounds.minY - 28) : 0
        let zoom = width / pageSize.width
        let pixels = CGSize(width: ceil(width * scale), height: ceil(pageSize.height * zoom * scale))
        guard pixels.width > 0, pixels.height > 0, pixels.width * pixels.height < 40_000_000,
              let ctx = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Page coordinates are y-down, from the page's top-left.
        ctx.translateBy(x: 0, y: pixels.height)
        ctx.scaleBy(x: scale * zoom, y: -scale * zoom)
        ctx.translateBy(x: 0, y: -top)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for stroke in drawing.strokes { draw(stroke, in: ctx, dark: dark) }
        return ctx.makeImage()
    }

    private static func draw(_ stroke: PKStroke, in ctx: CGContext, dark: Bool) {
        let ink = stroke.ink
        var color = ink.color.usingColorSpace(.sRGB) ?? .black
        if dark { color = darkLook(of: color) }
        // Highlighter: see-through, and flat across its width.
        let marker = ink.inkType == .marker
        let alpha = color.alphaComponent * (marker ? 0.45 : 1)
        let points = stroke.path.interpolatedPoints(by: .distance(0.6)).map { p in
            (at: p.location.applying(stroke.transform), width: max(0.5, p.size.width * scaleOf(stroke.transform)), opacity: p.opacity)
        }
        guard let first = points.first else { return }

        ctx.saveGState()
        if let mask = stroke.mask {
            var t = stroke.transform
            if let path = mask.cgPath.copy(using: &t) { ctx.addPath(path); ctx.clip() }
        }
        // One layer per stroke, so overlapping segments don't darken where they meet.
        ctx.setAlpha(alpha)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setStrokeColor(color.withAlphaComponent(1).cgColor)
        ctx.setFillColor(color.withAlphaComponent(1).cgColor)
        if points.count == 1 {
            ctx.fillEllipse(in: CGRect(x: first.at.x - first.width / 2, y: first.at.y - first.width / 2, width: first.width, height: first.width))
        }
        for (a, b) in zip(points, points.dropFirst()) {
            ctx.setLineWidth((a.width + b.width) / 2)
            ctx.setAlpha(ink.inkType == .pencil ? min(1, max(0.2, b.opacity)) : 1)
            ctx.move(to: a.at)
            ctx.addLine(to: b.at)
            ctx.strokePath()
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    private static func scaleOf(_ t: CGAffineTransform) -> CGFloat {
        sqrt(abs(t.a * t.d - t.b * t.c))
    }

    /// Ink as it looks on a dark page: light and dark swap, the hue stays (black writes white).
    private static func darkLook(of color: NSColor) -> NSColor {
        if #available(macOS 26.0, *) {
            return NSColor(cgColor: PKInkingToolReference.invertColor(color.cgColor).takeUnretainedValue()) ?? color
        }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.usingColorSpace(.sRGB)?.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return NSColor(hue: h, saturation: s, brightness: s < 0.1 ? 1 - b : max(b, 1 - b * 0.6), alpha: a)
    }
}

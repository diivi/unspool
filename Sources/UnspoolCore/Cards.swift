import CoreGraphics
import CoreText
import Foundation

/// How a song and a place look in a note, the way Apple's Journal shows them, drawn the same on
/// Mac and iPhone. CoreGraphics and CoreText only, so both apps share it.
///
/// Contexts are y-down: UIKit's, and an NSTextView's (it's flipped).
/// Song: a card tinted in the color of the app it plays in, the cover on the left with the app's
/// icon as a badge on its corner, title and artist beside it in the tint's color.
/// Place: a slim banner, a white pin on a red disc, "Place · City".
public enum Cards {
    public struct Tint {
        public let fill: CGColor
        public let ink: CGColor
    }

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }

    public static func tint(for song: Song, dark: Bool) -> Tint {
        switch (song.service, song.kind == "episode") {
        case (.spotify, _):
            dark ? Tint(fill: rgb(0.15, 0.31, 0.18), ink: rgb(0.64, 0.91, 0.64)) : Tint(fill: rgb(0.86, 0.95, 0.88), ink: rgb(0.07, 0.40, 0.18))
        case (.apple, true):
            dark ? Tint(fill: rgb(0.25, 0.15, 0.34), ink: rgb(0.86, 0.72, 0.99)) : Tint(fill: rgb(0.94, 0.90, 0.99), ink: rgb(0.44, 0.16, 0.62))
        case (.apple, false):
            dark ? Tint(fill: rgb(0.34, 0.13, 0.17), ink: rgb(1.0, 0.66, 0.71)) : Tint(fill: rgb(0.99, 0.90, 0.92), ink: rgb(0.68, 0.09, 0.19))
        }
    }

    public static func placeTint(dark: Bool) -> Tint {
        dark ? Tint(fill: rgb(0.24, 0.15, 0.18), ink: rgb(0.80, 0.74, 0.77)) : Tint(fill: rgb(0.99, 0.91, 0.92), ink: rgb(0.45, 0.32, 0.35))
    }

    /// "Spotify", "Apple Music" or "Apple Podcasts": shown when the artist isn't known.
    public static func serviceName(_ song: Song) -> String {
        switch song.service {
        case .spotify: "Spotify"
        case .apple: song.kind == "episode" ? "Apple Podcasts" : "Apple Music"
        }
    }

    // MARK: Sizes

    /// Space above and below a song card, and a place banner.
    public static let songMargin: CGFloat = 6
    public static let placeMargin: CGFloat = 3
    /// Neither gets wider than this, however wide the column.
    public static let maxWidth: CGFloat = 560

    public static func width(forLine available: CGFloat) -> CGFloat { min(max(200, available), maxWidth) }

    public static func lineHeight(_ font: CTFont) -> CGFloat {
        ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
    }

    /// The card itself (without margins), for these fonts. The cover is this minus 20, square.
    public static func songHeight(title: CTFont, subtitle: CTFont) -> CGFloat {
        ceil(lineHeight(title) + 2 + lineHeight(subtitle) + 44)
    }

    /// The banner itself (without margins), for the editor's font size.
    public static func placeHeight(fontSize: CGFloat) -> CGFloat { (fontSize * 1.8).rounded() }

    // MARK: Drawing

    /// `glyph` draws the white symbol on the drawn Apple badge (a note, or a podcast antenna);
    /// `icon` is the app's real icon when there is one.
    public static func drawSong(_ ctx: CGContext, in card: CGRect, song: Song, dark: Bool, title: CTFont, subtitle: CTFont,
                                cover: CGImage?, icon: CGImage?, glyph: ((CGRect) -> Void)?) {
        drawMedia(ctx, in: card, tint: tint(for: song, dark: dark), title: song.title,
                  subtitle: song.artist.isEmpty ? serviceName(song) : song.artist,
                  titleFont: title, subtitleFont: subtitle, cover: cover, icon: icon, squareCover: true, badgeFallback: { badge in
            drawBadge(ctx, in: badge, song: song, glyph: glyph)
        })
    }

    /// Something watched in a browser, or a pasted link: YouTube's red, otherwise gray.
    public static func webTint(for card: WebCard, dark: Bool) -> Tint {
        if card.isYouTube {
            return dark ? Tint(fill: rgb(0.32, 0.12, 0.12), ink: rgb(1.0, 0.70, 0.68)) : Tint(fill: rgb(0.99, 0.91, 0.90), ink: rgb(0.66, 0.10, 0.08))
        }
        return dark ? Tint(fill: rgb(0.17, 0.17, 0.19), ink: rgb(0.90, 0.90, 0.92)) : Tint(fill: rgb(0.94, 0.94, 0.95), ink: rgb(0.20, 0.20, 0.23))
    }

    /// The page's picture (a video's thumbnail is wide, so the frame is too), its site's icon as the badge.
    public static func drawWeb(_ ctx: CGContext, in card: CGRect, web: WebCard, dark: Bool, title: CTFont, subtitle: CTFont,
                               picture: CGImage?, icon: CGImage?, fallback: ((CGRect) -> Void)?) {
        let sub = web.subtitle.isEmpty ? WebCard.site(of: web.url) : web.subtitle
        drawMedia(ctx, in: card, tint: webTint(for: web, dark: dark), title: web.title, subtitle: sub,
                  titleFont: title, subtitleFont: subtitle, cover: picture, icon: icon, squareCover: false, badgeFallback: { badge in
            fallback?(badge)
        })
    }

    /// The shared layout: a tinted card, the picture on the left with a badge on its corner, two lines beside it.
    private static func drawMedia(_ ctx: CGContext, in card: CGRect, tint t: Tint, title: String, subtitle: String,
                                  titleFont: CTFont, subtitleFont: CTFont, cover: CGImage?, icon: CGImage?,
                                  squareCover: Bool, badgeFallback: (CGRect) -> Void) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.addPath(rounded(card, 14))
        ctx.setFillColor(t.fill)
        ctx.fillPath()

        // The cover, or a soft square in its place until it loads (so nothing jumps).
        let side = card.height - 20
        let w = squareCover ? side : (side * 16 / 9).rounded()
        let frame = CGRect(x: card.minX + 10, y: card.minY + 10, width: w, height: side)
        ctx.saveGState()
        ctx.addPath(rounded(frame, 8))
        ctx.clip()
        if let cover {
            draw(ctx, cover, filling: frame)
        } else {
            ctx.setFillColor(t.ink.copy(alpha: 0.14) ?? t.ink)
            ctx.fill(frame)
        }
        ctx.restoreGState()

        // The app's (or site's) icon on the cover's bottom-right corner, ringed in the card's color.
        let b = max(16, (side * 0.34).rounded())
        let badge = CGRect(x: frame.maxX - b * 0.7, y: frame.maxY - b * 0.7, width: b, height: b)
        ctx.addPath(rounded(badge.insetBy(dx: -2, dy: -2), (b + 4) * 0.25))
        ctx.setFillColor(t.fill)
        ctx.fillPath()
        if let icon {
            ctx.saveGState()
            ctx.addPath(rounded(badge, b * 0.225))
            ctx.clip()
            draw(ctx, icon, filling: badge)
            ctx.restoreGState()
        } else {
            badgeFallback(badge)
        }

        let x = frame.maxX + 16
        let width = card.maxX - 14 - x
        let block = lineHeight(titleFont) + 2 + lineHeight(subtitleFont)
        var y = (card.midY - block / 2).rounded()
        drawLine(ctx, line(title, font: titleFont, color: t.ink), x: x, top: y, width: width)
        y += lineHeight(titleFont) + 2
        drawLine(ctx, line(subtitle, font: subtitleFont, color: t.ink.copy(alpha: 0.85) ?? t.ink), x: x, top: y, width: width)
    }

    /// `pin` draws the white pin symbol in the red disc.
    public static func drawPlace(_ ctx: CGContext, in bar: CGRect, place: Place, dark: Bool, bold: CTFont, regular: CTFont,
                                 pin: ((CGRect) -> Void)?) {
        let t = placeTint(dark: dark)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.addPath(rounded(bar, min(10, bar.height / 2)))
        ctx.setFillColor(t.fill)
        ctx.fillPath()

        let d = bar.height - 8
        let disc = CGRect(x: bar.minX + 4, y: bar.minY + 4, width: d, height: d)
        ctx.saveGState()
        ctx.addEllipse(in: disc)
        ctx.clip()
        gradient(ctx, rgb(0.96, 0.45, 0.53), rgb(0.85, 0.25, 0.36), in: disc)
        ctx.restoreGState()
        pin?(disc)

        let text = NSMutableAttributedString(attributedString: line(place.title, font: bold, color: t.ink))
        if let sub = place.subtitle { text.append(line(" · " + sub, font: regular, color: t.ink)) }
        let x = disc.maxX + 9
        drawLine(ctx, text, x: x, top: bar.midY - lineHeight(regular) / 2, width: bar.maxX - 12 - x)
    }

    // MARK: Pieces

    /// Until there's a real app icon: Spotify's mark, or Apple's gradient square with `glyph`.
    private static func drawBadge(_ ctx: CGContext, in r: CGRect, song: Song, glyph: ((CGRect) -> Void)?) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let square = rounded(r, r.width * 0.225)
        switch song.service {
        case .spotify:
            ctx.addPath(square)
            ctx.setFillColor(rgb(0, 0, 0))
            ctx.fillPath()
            let c = r.insetBy(dx: r.width * 0.1, dy: r.width * 0.1)
            ctx.setFillColor(rgb(0.12, 0.84, 0.38))
            ctx.fillEllipse(in: c)
            // The three arcs.
            ctx.setStrokeColor(rgb(0, 0, 0))
            ctx.setLineCap(.round)
            for (i, (w, weight)) in [(0.62, 0.11), (0.52, 0.09), (0.42, 0.075)].enumerated() {
                let d = c.width
                let y = c.minY + d * (0.36 + 0.17 * CGFloat(i))
                let half = d * w / 2
                ctx.move(to: CGPoint(x: c.midX - half, y: y))
                ctx.addQuadCurve(to: CGPoint(x: c.midX + half, y: y + d * 0.03), control: CGPoint(x: c.midX, y: y - d * 0.12))
                ctx.setLineWidth(d * weight)
                ctx.strokePath()
            }
        case .apple:
            let podcast = song.kind == "episode"
            ctx.saveGState()
            ctx.addPath(square)
            ctx.clip()
            gradient(ctx, podcast ? rgb(0.84, 0.43, 0.98) : rgb(0.98, 0.36, 0.44),
                     podcast ? rgb(0.53, 0.18, 0.77) : rgb(0.98, 0.14, 0.23), in: r)
            ctx.restoreGState()
            glyph?(r)
        }
    }

    private static func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
        let k = max(0, min(radius, r.width / 2, r.height / 2))
        return CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil)
    }

    private static func gradient(_ ctx: CGContext, _ top: CGColor, _ bottom: CGColor, in r: CGRect) {
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: [0, 1])
        else { return }
        ctx.drawLinearGradient(g, start: CGPoint(x: r.midX, y: r.minY), end: CGPoint(x: r.midX, y: r.maxY), options: [])
    }

    /// Fills `rect` with the image, cropping what spills over, right side up in a y-down context.
    private static func draw(_ ctx: CGContext, _ image: CGImage, filling rect: CGRect) {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard w > 0, h > 0 else { return }
        let s = max(rect.width / w, rect.height / h)
        let r = CGRect(x: rect.midX - w * s / 2, y: rect.midY - h * s / 2, width: w * s, height: h * s)
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.translateBy(x: 0, y: r.minY + r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: r)
        ctx.restoreGState()
    }

    private static func line(_ text: String, font: CTFont, color: CGColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ])
    }

    /// One line from `top` down, cut short with "…" when wider than `width`.
    private static func drawLine(_ ctx: CGContext, _ text: NSAttributedString, x: CGFloat, top: CGFloat, width: CGFloat) {
        guard text.length > 0, width > 4 else { return }
        var ctLine = CTLineCreateWithAttributedString(text)
        if CTLineGetTypographicBounds(ctLine, nil, nil, nil) > Double(width) {
            let attrs = text.attributes(at: text.length - 1, effectiveRange: nil)
            let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attrs))
            ctLine = CTLineCreateTruncatedLine(ctLine, Double(width), .end, dots) ?? ctLine
        }
        var ascent: CGFloat = 0
        _ = CTLineGetTypographicBounds(ctLine, &ascent, nil, nil)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.translateBy(x: x, y: top + ascent)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = .zero
        CTLineDraw(ctLine, ctx)
        ctx.restoreGState()
    }
}

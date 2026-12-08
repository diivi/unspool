import UIKit

/// Draws what sits behind the text: the bar beside a quote and the soft pill behind a #tag.
final class UnspoolLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage, storage.length > 0, let tc = textContainers.first else { return }
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        guard chars.length > 0 else { return }
        storage.enumerateAttribute(.unspoolQuote, in: chars) { value, range, _ in
            guard value != nil else { return }
            // From the first character that's drawn: a hidden "> " has no real position.
            var first = range.location
            while first < NSMaxRange(range) - 1, storage.attribute(.unspoolMarkup, at: first, effectiveRange: nil) != nil,
                  !isValidGlyphIndex(glyphIndexForCharacter(at: first)) || propertyForGlyph(at: glyphIndexForCharacter(at: first)) == .null {
                first += 1
            }
            let top = lineFragmentUsedRect(forGlyphAt: glyphIndexForCharacter(at: first), effectiveRange: nil)
            let bottom = lineFragmentUsedRect(forGlyphAt: glyphIndexForCharacter(at: NSMaxRange(range) - 1), effectiveRange: nil)
            let bar = CGRect(x: origin.x + 1, y: origin.y + top.minY + 2, width: 3, height: max(6, bottom.maxY - top.minY - 2))
            Theme.tertiary.withAlphaComponent(0.6).setFill()
            UIBezierPath(roundedRect: bar, cornerRadius: 1.5).fill()
        }
        Theme.tagFill.setFill()
        storage.enumerateAttribute(.unspoolTag, in: chars) { value, range, _ in
            guard value != nil else { return }
            let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont ?? .systemFont(ofSize: 17)
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                    in: tc) { rect, _ in
                let g = self.glyphIndex(for: CGPoint(x: rect.midX, y: rect.midY), in: tc)
                let frag = self.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
                let baseline = frag.minY + self.location(forGlyphAt: g).y
                let top = baseline - font.ascender + font.pointSize * 0.06
                let bottom = baseline - font.descender + font.pointSize * 0.02
                let pad = (font.pointSize * 0.25).rounded()
                let pill = CGRect(x: origin.x + rect.minX - pad, y: origin.y + top, width: rect.width + pad * 2, height: bottom - top)
                UIBezierPath(roundedRect: pill, cornerRadius: min(6, pill.height / 2)).fill()
            }
        }
    }
}

/// The editor's text view: a caret as tall as the text (not the 1.5× line), pasting images and
/// links, and a hook for each typed change.
final class UnspoolTextView: UITextView {
    var onPasteImages: (([UIImage]) -> Bool)?
    /// Return pressed: true when it was handled (a list continued or ended).
    var onReturn: (() -> Bool)?

    override func insertText(_ text: String) {
        if text == "\n", selectedRange.length == 0, markedTextRange == nil, onReturn?() == true { return }
        super.insertText(text)
    }
    var caretFont: () -> UIFont = { .systemFont(ofSize: 17) }

    override func caretRect(for position: UITextPosition) -> CGRect {
        var r = super.caretRect(for: position)
        let font = (typingAttributes[.font] as? UIFont) ?? caretFont()
        let want = ceil(font.lineHeight) + 1
        if r.height > want + 1 { r.size.height = want }
        return r
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), UIPasteboard.general.hasImages { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        let pb = UIPasteboard.general
        if pasteLinkOverSelection(pb) { return }
        if !pb.hasStrings, pb.hasImages, let images = pb.images, onPasteImages?(images) == true { return }
        // Plain text only: styled text from the web would carry its fonts in.
        if let s = pb.string { insertText(s); return }
        super.paste(sender)
    }

    /// Select some words and paste a web address: they become [words](address).
    private func pasteLinkOverSelection(_ pb: UIPasteboard) -> Bool {
        let sel = selectedRange
        guard sel.length > 0, sel.length < 500, let address = pb.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !address.contains(where: \.isWhitespace), address.contains("://") || address.lowercased().hasPrefix("www."),
              Self.webURL(address) != nil, let range = textRange(sel) else { return false }
        let words = (text as NSString).substring(with: sel)
        guard !words.contains("\n"), !words.contains("\u{FFFC}") else { return false }
        let label = words.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        replace(range, withText: "[\(label)](\(address))")
        return true
    }

    func textRange(_ r: NSRange) -> UITextRange? {
        guard let start = position(from: beginningOfDocument, offset: r.location),
              let end = position(from: start, offset: r.length) else { return nil }
        return textRange(from: start, to: end)
    }

    /// "www.x.com" opens as https://www.x.com.
    static func webURL(_ address: String) -> URL? {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = a.range(of: "^[a-z][a-z0-9+.-]*:", options: [.regularExpression, .caseInsensitive]) != nil ? a : "https://" + a
        guard let url = URL(string: full), let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url
    }

    /// The character under a point in the text view's coordinates, if the point is on it.
    func characterIndex(at point: CGPoint) -> Int? {
        let p = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        var fraction: CGFloat = 0
        let glyph = layoutManager.glyphIndex(for: p, in: textContainer, fractionOfDistanceThroughGlyph: &fraction)
        guard glyph < layoutManager.numberOfGlyphs else { return nil }
        let rect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        guard rect.insetBy(dx: -4, dy: -4).contains(p) else { return nil }
        return layoutManager.characterIndexForGlyph(at: glyph)
    }
}

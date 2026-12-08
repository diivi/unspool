import UIKit

extension NSAttributedString.Key {
    /// Markdown punctuation (# ** _ ` ~~ [[ ]] >) that hides when the caret is elsewhere.
    static let unspoolMarkup = NSAttributedString.Key("UnspoolMarkup")
    /// A web address (String) on a pasted URL or the text of a [text](url) link.
    static let unspoolURL = NSAttributedString.Key("UnspoolURL")
    /// A #tag (its key). The editor draws a pill behind it.
    static let unspoolTag = NSAttributedString.Key("UnspoolTag")
    /// A block-quote line: the editor draws a bar beside it.
    static let unspoolQuote = NSAttributedString.Key("UnspoolQuote")
}

/// Hides markdown punctuation everywhere except the paragraphs the caret is in, like Bear and
/// Obsidian's live preview. The characters stay in the text and in the file: their glyphs are
/// generated as "null", so they take no space and draw nothing. Move onto a line to edit them.
@MainActor
final class MarkupHider: NSObject, NSLayoutManagerDelegate {
    var enabled = false
    /// Paragraphs that show their markup: the ones holding the selection.
    private(set) var revealed = NSRange(location: NSNotFound, length: 0)
    private var scratch: [NSLayoutManager.GlyphProperty] = []

    nonisolated func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                                   properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                                   characterIndexes charIndexes: UnsafePointer<Int>, font aFont: UIFont,
                                   forGlyphRange glyphRange: NSRange) -> Int {
        MainActor.assumeIsolated { generate(layoutManager, glyphs, props, charIndexes, aFont, glyphRange) }
    }

    private func generate(_ layoutManager: NSLayoutManager, _ glyphs: UnsafePointer<CGGlyph>,
                          _ props: UnsafePointer<NSLayoutManager.GlyphProperty>, _ charIndexes: UnsafePointer<Int>,
                          _ aFont: UIFont, _ glyphRange: NSRange) -> Int {
        guard enabled, glyphRange.length > 0, let storage = layoutManager.textStorage else { return 0 }
        let count = glyphRange.length
        let first = charIndexes[0], last = charIndexes[count - 1]
        guard first <= last, last < storage.length else { return 0 }

        // Fast path: most runs contain no markup at all.
        var any = false
        storage.enumerateAttribute(.unspoolMarkup, in: NSRange(location: first, length: last - first + 1),
                                   options: .longestEffectiveRangeNotRequired) { value, _, stop in
            if value != nil { any = true; stop.pointee = true }
        }
        guard any else { return 0 }

        scratch.removeAll(keepingCapacity: true)
        var changed = false
        var run = NSRange(location: 0, length: 0)
        var isMarkup = false
        for i in 0..<count {
            let ci = charIndexes[i]
            if !NSLocationInRange(ci, run) {
                isMarkup = storage.attribute(.unspoolMarkup, at: ci, effectiveRange: &run) != nil
            }
            if isMarkup, !NSLocationInRange(ci, revealed) {
                scratch.append(.null)
                changed = true
            } else {
                scratch.append(props[i])
            }
        }
        guard changed else { return 0 }
        scratch.withUnsafeBufferPointer { buffer in
            layoutManager.setGlyphs(glyphs, properties: buffer.baseAddress!, characterIndexes: charIndexes,
                                    font: aFont, forGlyphRange: glyphRange)
        }
        return count
    }

    /// Call when the selection moves: shows markup in the new paragraphs, hides it in the old.
    func reveal(selection: NSRange, in textView: UITextView) {
        let ns = textView.text as NSString
        let location = min(selection.location, ns.length)
        let paragraphs = ns.paragraphRange(for: NSRange(location: location, length: min(selection.length, ns.length - location)))
        guard paragraphs != revealed else { return }
        let old = revealed
        revealed = paragraphs
        guard enabled else { return }
        invalidate([old, paragraphs], in: textView)
    }

    /// The paragraph style's line spacing is added below each line, and TextKit 1 counts it
    /// in the line's used rect, so the caret hung that far below the text. Lines keep their
    /// height (the rhythm stays 1.5×); only the used rect, which the caret follows, is trimmed
    /// to the text itself.
    nonisolated func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<CGRect>,
                                   lineFragmentUsedRect: UnsafeMutablePointer<CGRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                                   in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        guard glyphRange.length > 0, let storage = layoutManager.textStorage else { return false }
        let chars = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        guard chars.location < storage.length,
              let style = storage.attribute(.paragraphStyle, at: chars.location, effectiveRange: nil) as? NSParagraphStyle,
              style.lineSpacing > 0 else { return false }
        // The tallest font on the line: that's the text's own height.
        var natural: CGFloat = 0
        storage.enumerateAttribute(.font, in: NSIntersectionRange(chars, NSRange(location: 0, length: storage.length))) { value, _, _ in
            if let font = value as? UIFont { natural = max(natural, font.lineHeightTK) }
        }
        var used = lineFragmentUsedRect.pointee
        // Only lines that actually got the spacing (TextKit skips it on the very last line).
        guard used.height - style.lineSpacing >= natural - 0.5 else { return false }
        used.size.height -= style.lineSpacing
        lineFragmentUsedRect.pointee = used
        return true
    }

    func setEnabled(_ on: Bool, in textView: UITextView) {
        guard on != enabled else { return }
        enabled = on
        invalidate([NSRange(location: 0, length: (textView.text as NSString).length)], in: textView)
    }

    private func invalidate(_ ranges: [NSRange], in textView: UITextView) {
        let lm = textView.layoutManager
        let ns = textView.text as NSString
        let all = NSRange(location: 0, length: ns.length)
        for r in ranges where r.location != NSNotFound {
            let clamped = NSIntersectionRange(r, all)
            guard clamped.location < ns.length || clamped.length > 0 else { continue }
            let range = ns.paragraphRange(for: clamped)
            guard range.length > 0 else { continue }
            lm.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
            lm.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        }
        textView.setNeedsDisplay()
    }
}

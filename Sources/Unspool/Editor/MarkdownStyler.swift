import AppKit
import UnspoolCore

/// Styles markdown in place as you type. The text on disk stays plain.
/// Only the paragraphs touched by an edit are restyled.
@MainActor
final class MarkdownStyler: NSObject, @preconcurrency NSTextStorageDelegate {
    private(set) var baseFont: NSFont = Theme.editorFont()
    private(set) var paragraph = NSParagraphStyle()
    private var centered = NSParagraphStyle()
    private var quote = NSParagraphStyle()
    private var tableRow = NSParagraphStyle()
    var liveMarkdown = Settings.liveMarkdown

    var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: baseFont, .foregroundColor: Theme.text, .paragraphStyle: paragraph]
    }

    override init() {
        super.init()
        setFont(baseFont)
    }

    func setFont(_ font: NSFont) {
        baseFont = font
        // freewrite's rhythm: each line takes 1.5 × the font size.
        let natural = NSLayoutManager().defaultLineHeight(for: font)
        let p = NSMutableParagraphStyle()
        p.lineSpacing = max(0, font.pointSize * 1.5 - natural)
        paragraph = p.copy() as! NSParagraphStyle
        let c = p.mutableCopy() as! NSMutableParagraphStyle
        c.alignment = .center
        centered = c.copy() as! NSParagraphStyle
        let q = p.mutableCopy() as! NSMutableParagraphStyle
        q.firstLineHeadIndent = 18
        q.headIndent = 18
        quote = q.copy() as! NSParagraphStyle
        // Table rows: the line's extra room split above and below the text, so it sits mid-cell.
        let t = NSMutableParagraphStyle()
        let room = max(8, font.pointSize * 1.5 - natural + 6)
        t.paragraphSpacingBefore = (room / 2).rounded()
        t.lineSpacing = (room / 2).rounded()
        tableRow = t.copy() as! NSParagraphStyle
    }

    // MARK: NSTextStorageDelegate

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        let ns = textStorage.string as NSString
        // A table restyles as a whole: one cell's width moves every row's columns.
        let range = Self.widenToTables(ns, ns.paragraphRange(for: editedRange))
        style(textStorage, in: range)
    }

    func styleAll(_ storage: NSTextStorage) {
        storage.beginEditing()
        style(storage, in: NSRange(location: 0, length: storage.length))
        storage.endEditing()
    }

    // MARK: Styling

    private static let clearKeys: [NSAttributedString.Key] = [
        .underlineStyle, .strikethroughStyle, .backgroundColor, .obliqueness, .unspoolLink, .cursor, .toolTip,
        .unspoolMarkup, .unspoolQuote, .unspoolURL, .underlineColor, .unspoolTag, .kern, .unspoolTable,
    ]

    nonisolated(unsafe) private static let bold = try! NSRegularExpression(pattern: #"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    nonisolated(unsafe) private static let italic = try! NSRegularExpression(
        pattern: #"(?<![\*\w])(\*|_)(?=[^\s\*_])(.+?)(?<=[^\s\*_])\1(?![\*\w])"#)
    nonisolated(unsafe) private static let code = try! NSRegularExpression(pattern: #"`[^`\n]+`"#)
    nonisolated(unsafe) private static let underline = try! NSRegularExpression(pattern: #"<u>(?=\S)(.+?)(?<=\S)</u>"#)
    /// ==highlight== (Obsidian), or <mark class="pink">…</mark> for the other colours.
    nonisolated(unsafe) private static let highlight = try! NSRegularExpression(pattern: #"==(?=[^\s=])(.+?)(?<=[^\s=])=="#)
    nonisolated(unsafe) private static let mark = try! NSRegularExpression(pattern: #"<mark(?: class="(\w+)")?>(.+?)</mark>"#)
    nonisolated(unsafe) private static let strike = try! NSRegularExpression(pattern: #"~~(?=\S)(.+?)(?<=\S)~~"#)
    /// [text](https://…): group 1 is the text, group 2 the address.
    nonisolated(unsafe) private static let mdLink = try! NSRegularExpression(
        pattern: #"(?<!!)\[([^\[\]\n]+)\]\(([^()\s]+(?:\([^()\s]*\))?)\)"#)
    nonisolated(unsafe) private static let bareURL = try! NSRegularExpression(
        pattern: #"(?<![\w@/])(?:https?://|www\.)[^\s<>\[\]"]+"#, options: [.caseInsensitive])

    func style(_ s: NSTextStorage, in range: NSRange) {
        guard range.length > 0, NSMaxRange(range) <= s.length else { return }
        let range = Self.widenToTables(s.string as NSString, range)
        styleText(s, in: range)
        // Setting our font undid macOS's fallback fonts (this runs after it fixes them), so emoji
        // like 📅 drew as blanks: the text font has no glyph for them. Pick the fallbacks again.
        s.fixFontAttribute(in: range)
    }

    private func styleText(_ s: NSTextStorage, in range: NSRange) {
        s.addAttributes(baseAttributes, range: range)
        for key in Self.clearKeys { s.removeAttribute(key, range: range) }

        let ns = s.string as NSString
        // Line-level constructs.
        ns.enumerateSubstrings(in: range, options: [.byParagraphs, .substringNotRequired]) { _, lineRange, _, _ in
            self.styleLine(s, ns, lineRange)
        }
        guard liveMarkdown else { styleLinks(s, ns, range); styleWebLinks(s, ns, range); styleTags(s, ns, range); return }

        let text = s.string
        Self.code.enumerateMatches(in: text, range: range) { m, _, _ in
            guard let r = m?.range else { return }
            s.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: self.baseFont.pointSize * 0.9, weight: .regular),
                             .backgroundColor: Theme.codeBackground], range: r)
            self.markup(s, NSRange(location: r.location, length: 1))
            self.markup(s, NSRange(location: NSMaxRange(r) - 1, length: 1))
        }
        Self.bold.enumerateMatches(in: text, range: range) { m, _, _ in
            guard let m else { return }
            self.convert(s, m.range, trait: .boldFontMask)
            self.markup(s, NSRange(location: m.range.location, length: 2))
            self.markup(s, NSRange(location: NSMaxRange(m.range) - 2, length: 2))
        }
        Self.italic.enumerateMatches(in: text, range: range) { m, _, _ in
            guard let m else { return }
            self.convert(s, m.range, trait: .italicFontMask)
            self.markup(s, NSRange(location: m.range.location, length: 1))
            self.markup(s, NSRange(location: NSMaxRange(m.range) - 1, length: 1))
        }
        Self.strike.enumerateMatches(in: text, range: range) { m, _, _ in
            guard let m else { return }
            s.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: m.range)
            s.addAttribute(.foregroundColor, value: Theme.secondary, range: m.range)
            self.markup(s, NSRange(location: m.range.location, length: 2))
            self.markup(s, NSRange(location: NSMaxRange(m.range) - 2, length: 2))
        }
        Self.underline.enumerateMatches(in: text, range: range) { m, _, _ in
            guard let m else { return }
            s.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: m.range(at: 1))
            self.markup(s, NSRange(location: m.range.location, length: 3))
            self.markup(s, NSRange(location: NSMaxRange(m.range) - 4, length: 4))
        }
        styleLinks(s, ns, range)
        styleWebLinks(s, ns, range)
        styleTags(s, ns, range)
        styleTables(s, ns, range)
        // Last: highlights use the background colour, which the steps above read as "inside code".
        Self.highlight.enumerateMatches(in: text, range: range) { m, _, _ in
            guard let m, s.attribute(.backgroundColor, at: m.range.location, effectiveRange: nil) == nil else { return }
            s.addAttribute(.backgroundColor, value: Theme.highlight("yellow"), range: m.range)
            self.markup(s, NSRange(location: m.range.location, length: 2))
            self.markup(s, NSRange(location: NSMaxRange(m.range) - 2, length: 2))
        }
        Self.mark.enumerateMatches(in: text, range: range) { m, _, _ in
            guard let m, s.attribute(.backgroundColor, at: m.range.location, effectiveRange: nil) == nil else { return }
            let color = m.range(at: 1).location == NSNotFound ? "yellow" : ns.substring(with: m.range(at: 1))
            s.addAttribute(.backgroundColor, value: Theme.highlight(color), range: m.range)
            self.markup(s, NSRange(location: m.range.location, length: m.range(at: 2).location - m.range.location))
            self.markup(s, NSRange(location: NSMaxRange(m.range(at: 2)), length: 7))
        }
    }

    // MARK: Tables

    static func isTableLine(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("|") && t.count >= 2
    }

    static func isSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("|") && t.contains("-") && t.allSatisfy { "|-: ".contains($0) }
    }

    /// `range` grown to whole tables where it touches one.
    static func widenToTables(_ ns: NSString, _ range: NSRange) -> NSRange {
        guard ns.length > 0 else { return range }
        var start = range.location, end = NSMaxRange(range)
        func line(at i: Int) -> NSRange { ns.lineRange(for: NSRange(location: min(max(0, i), ns.length - 1), length: 0)) }
        guard isTableLine(ns.substring(with: line(at: start))) || (end > start && isTableLine(ns.substring(with: line(at: end - 1)))) else { return range }
        while start > 0 {
            let prev = line(at: start - 1)
            guard isTableLine(ns.substring(with: prev)) else { break }
            start = prev.location
        }
        while end < ns.length {
            let next = line(at: end)
            guard isTableLine(ns.substring(with: next)) else { break }
            end = NSMaxRange(next)
        }
        return NSRange(location: start, length: end - start)
    }

    /// The table blocks (each a run of "|" lines whose 2nd line is |---|) in `range`.
    static func tables(in ns: NSString, range: NSRange) -> [[NSRange]] {
        var blocks: [[NSRange]] = []
        var current: [NSRange] = []
        func close() {
            if current.count >= 2, isSeparator(ns.substring(with: current[1])) { blocks.append(current) }
            current = []
        }
        ns.enumerateSubstrings(in: range, options: [.byLines]) { line, lineRange, _, _ in
            if let line, isTableLine(line) { current.append(lineRange) } else { close() }
        }
        close()
        return blocks
    }

    /// The cells of a row: the text between each pair of pipes.
    static func cells(in ns: NSString, row: NSRange) -> [NSRange] {
        var pipes: [Int] = []
        var escaped = false
        for i in row.location..<NSMaxRange(row) {
            let c = ns.character(at: i)
            if c == 92 { escaped.toggle(); continue }
            if c == 124, !escaped { pipes.append(i) }
            escaped = false
        }
        guard pipes.count >= 2 else { return [] }
        return zip(pipes, pipes.dropFirst()).map { NSRange(location: $0 + 1, length: $1 - $0 - 1) }
    }

    /// A table: the header bold, the |---| row folded flat (a line is drawn there), the pipes faint,
    /// and each column lined up by widening the space before its closing pipe.
    private func styleTables(_ s: NSTextStorage, _ ns: NSString, _ range: NSRange) {
        guard ns.substring(with: range).contains("|") else { return }
        for block in Self.tables(in: ns, range: range) {
            let rows = block.enumerated().filter { $0.offset != 1 }.map(\.element)
            let bold = NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)
            for (i, row) in block.enumerated() {
                s.addAttribute(.unspoolTable, value: i == 0 ? "header" : i == 1 ? "rule" : "row", range: row)
                let ln = NSMaxRange(row) > row.location && ns.character(at: NSMaxRange(row) - 1) == 10 ? NSRange(location: row.location, length: row.length - 1) : row
                if i == 0 { s.addAttribute(.font, value: bold, range: ln) }
                if i == 1 {
                    // The |---| line shrinks to a thin strip; the editor draws the header's rule in it.
                    // (Its characters stay real, unlike hidden markup, so the strip keeps its place.)
                    let thin = NSMutableParagraphStyle()
                    thin.minimumLineHeight = 1
                    thin.maximumLineHeight = 1
                    s.addAttributes([.font: NSFont.systemFont(ofSize: 2), .foregroundColor: NSColor.clear, .paragraphStyle: thin], range: row)
                    continue
                }
                // Cells sit in the middle of their row; the pipes stay (they're the file's table) but
                // don't show: the editor draws the grid where they are.
                s.addAttribute(.paragraphStyle, value: tableRow, range: row)
                for c in 0..<ln.length where ns.character(at: ln.location + c) == 124 {
                    s.addAttribute(.foregroundColor, value: NSColor.clear, range: NSRange(location: ln.location + c, length: 1))
                }
            }
            // Column widths from what's in each cell (as styled now).
            var widths: [CGFloat] = []
            var measured: [[CGFloat]] = []
            for row in rows {
                let cells = Self.cells(in: ns, row: row)
                var w: [CGFloat] = []
                for (i, c) in cells.enumerated() {
                    let width = c.length == 0 ? 0 : s.attributedSubstring(from: c).size().width
                    w.append(width)
                    if i < widths.count { widths[i] = max(widths[i], width) } else { widths.append(width) }
                }
                measured.append(w)
            }
            let gap = (baseFont.pointSize * 1.2).rounded()
            for (row, w) in zip(rows, measured) {
                let cells = Self.cells(in: ns, row: row)
                for (i, c) in cells.enumerated() {
                    let extra = widths[i] - w[i] + gap
                    // The space goes after the cell's last character (or after the opening pipe if empty).
                    let at = c.length > 0 ? NSMaxRange(c) - 1 : c.location - 1
                    s.addAttribute(.kern, value: extra, range: NSRange(location: at, length: 1))
                }
            }
        }
    }

    /// #topics: violet on a soft pill (drawn by the text view). Not inside code or links.
    private func styleTags(_ s: NSTextStorage, _ ns: NSString, _ range: NSRange) {
        guard ns.substring(with: range).contains("#") else { return }
        var inFence = false
        ns.enumerateSubstrings(in: range, options: [.byParagraphs]) { line, lineRange, _, _ in
            guard let line else { return }
            if line.hasPrefix("```") { inFence.toggle(); return }
            guard !inFence, line.contains("#") else { return }
            // "#weight 72.4 kg": the value shares the tag's capsule.
            let values = line.contains(where: \.isNumber) ? Measures.matches(in: ns as String, range: lineRange) : []
            for tag in TagParser.tags(in: ns, range: lineRange) {
                let at = tag.range.location
                let whole = values.first { $0.range.location == at }?.range ?? tag.range
                if s.attribute(.backgroundColor, at: at, effectiveRange: nil) != nil
                    || s.attribute(.unspoolLink, at: at, effectiveRange: nil) != nil
                    || s.attribute(.unspoolURL, at: at, effectiveRange: nil) != nil { continue }
                // A label, not a word: a bit smaller, centered on the line, its "#" fainter.
                let font = s.attribute(.font, at: at, effectiveRange: nil) as? NSFont ?? self.baseFont
                let small = NSFontManager.shared.convert(font, toSize: (font.pointSize * 0.84).rounded())
                s.addAttributes([.foregroundColor: Theme.tag, .unspoolTag: tag.key, .font: small,
                                 .baselineOffset: ((font.capHeight - small.capHeight) / 2).rounded()], range: whole)
                s.addAttribute(.foregroundColor, value: Theme.tag.withAlphaComponent(0.5), range: NSRange(location: at, length: 1))
                // Widen the spaces on either side so the capsule has room: next to a word, just enough
                // that the gap past the capsule reads like a normal space; between two tags, enough
                // that "#a #b" stays two capsules.
                let beside = (font.pointSize * 0.55).rounded(), between = (font.pointSize * 0.8).rounded()
                let before = at - 1, after = NSMaxRange(whole)
                if before >= 0, before < ns.length, ns.character(at: before) == 32 {
                    let tagBefore = before > 0 && s.attribute(.unspoolTag, at: before - 1, effectiveRange: nil) != nil
                    s.addAttribute(.kern, value: tagBefore ? between : beside, range: NSRange(location: before, length: 1))
                }
                if after < ns.length, ns.character(at: after) == 32 {
                    let tagAfter = after + 1 < ns.length && ns.character(at: after + 1) == 35
                    s.addAttribute(.kern, value: tagAfter ? between : beside, range: NSRange(location: after, length: 1))
                }
            }
        }
    }

    private func styleLine(_ s: NSTextStorage, _ ns: NSString, _ r: NSRange) {
        guard r.length > 0 else { return }
        let line = ns.substring(with: r)

        if line.trimmingCharacters(in: .whitespaces) == "\u{FFFC}" {
            // Images sit centered; cards follow Settings.cardLayout (centered, or lined up with the text).
            let at = r.location + (line as NSString).range(of: "\u{FFFC}").location
            let a = s.attribute(.attachment, at: at, effectiveRange: nil)
            // Pictures, files and cards all follow Settings.cardLayout.
            _ = a
            if Settings.cardLayout == "centered" {
                s.addAttribute(.paragraphStyle, value: centered, range: r)
            }
            return
        }
        guard liveMarkdown else { return }

        var hashes = 0
        for ch in line { if ch == "#" { hashes += 1 } else { break } }
        if hashes > 0, hashes <= 6, line.count > hashes, line[line.index(line.startIndex, offsetBy: hashes)] == " " {
            let scale: CGFloat = [1.6, 1.35, 1.15, 1.05, 1.0, 1.0][hashes - 1]
            let f = NSFontManager.shared.convert(baseFont.withSize(baseFont.pointSize * scale), toHaveTrait: .boldFontMask)
            s.addAttribute(.font, value: f, range: r)
            markup(s, NSRange(location: r.location, length: hashes + 1))
            return
        }
        if line.hasPrefix("> ") || line == ">" {
            s.addAttributes([.foregroundColor: Theme.secondary, .paragraphStyle: quote, .unspoolQuote: true], range: r)
            markup(s, NSRange(location: r.location, length: line.hasPrefix("> ") ? 2 : 1))
            return
        }
        if line.hasPrefix("```") {
            s.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: baseFont.pointSize * 0.9, weight: .regular),
                             .foregroundColor: Theme.tertiary], range: r)
            return
        }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.count >= 3, Set(trimmed).count == 1, "-*_".contains(trimmed.first!) {
            dim(s, r)
            return
        }
        // List markers: "- ", "* ", "+ ", "1. ", "- [ ] ".
        let leading = line.prefix { $0 == " " || $0 == "\t" }.count
        let rest = line.dropFirst(leading)
        var marker = 0
        if let f = rest.first, "-*+".contains(f), rest.dropFirst().first == " " {
            marker = 2
            if rest.dropFirst(2).hasPrefix("[ ] ") || rest.dropFirst(2).hasPrefix("[x] ") { marker = 6 }
        } else {
            let digits = rest.prefix { $0.isNumber }.count
            if digits > 0, rest.dropFirst(digits).hasPrefix(". ") { marker = digits + 2 }
        }
        if marker > 0 { s.addAttribute(.foregroundColor, value: Theme.secondary, range: NSRange(location: r.location + leading, length: marker)) }
    }

    private func styleLinks(_ s: NSTextStorage, _ ns: NSString, _ range: NSRange) {
        for link in LinkParser.links(in: ns, range: range) where !link.isEmbed {
            s.addAttributes([.foregroundColor: Theme.link, .unspoolLink: link.target], range: link.range)
            // [[Target|shown text]]: away from the caret only "shown text" remains.
            var opening = 2
            if let alias = link.alias {
                opening = max(2, link.range.length - 2 - (alias as NSString).length)
            }
            markup(s, NSRange(location: link.range.location, length: opening))
            markup(s, NSRange(location: NSMaxRange(link.range) - 2, length: 2))
        }
    }

    /// Web addresses and [text](url) links: link color with a soft underline (notes have none),
    /// ⌘-click opens them in the browser. Away from the caret a [text](url) shows only "text".
    private func styleWebLinks(_ s: NSTextStorage, _ ns: NSString, _ range: NSRange) {
        let text = s.string
        let look: [NSAttributedString.Key: Any] = [
            .foregroundColor: Theme.link, .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: Theme.link.withAlphaComponent(0.4),
        ]
        func inCode(_ r: NSRange) -> Bool { s.attribute(.backgroundColor, at: r.location, effectiveRange: nil) != nil }
        Self.mdLink.enumerateMatches(in: text, range: range) { m, _, _ in
            guard let m, !inCode(m.range) else { return }
            let label = m.range(at: 1), address = ns.substring(with: m.range(at: 2))
            var attrs = look
            attrs[.unspoolURL] = address
            s.addAttributes(attrs, range: label)
            s.addAttribute(.unspoolURL, value: address, range: m.range)
            self.markup(s, NSRange(location: m.range.location, length: 1))
            self.markup(s, NSRange(location: NSMaxRange(label), length: NSMaxRange(m.range) - NSMaxRange(label)))
        }
        Self.bareURL.enumerateMatches(in: text, range: range) { m, _, _ in
            guard let m, !inCode(m.range), s.attribute(.unspoolURL, at: m.range.location, effectiveRange: nil) == nil else { return }
            let r = Self.trimURL(m.range, in: ns)
            guard r.length > 4 else { return }
            var attrs = look
            attrs[.unspoolURL] = ns.substring(with: r)
            s.addAttributes(attrs, range: r)
        }
    }

    /// "see https://x.com/a." → leaves the period out; keeps ")" only when it closes a "(" inside.
    private static func trimURL(_ r: NSRange, in ns: NSString) -> NSRange {
        var r = r
        while r.length > 0 {
            let last = ns.character(at: NSMaxRange(r) - 1)
            let ch = Character(UnicodeScalar(last) ?? " ")
            if ".,;:!?'*_~".contains(ch) { r.length -= 1; continue }
            if ch == ")" {
                let body = ns.substring(with: r)
                if body.filter({ $0 == ")" }).count > body.filter({ $0 == "(" }).count { r.length -= 1; continue }
            }
            break
        }
        return r
    }

    private func dim(_ s: NSTextStorage, _ r: NSRange) {
        guard r.location >= 0, NSMaxRange(r) <= s.length else { return }
        s.addAttribute(.foregroundColor, value: Theme.tertiary, range: r)
    }

    /// Punctuation that is dimmed, and hidden when the caret is on another line.
    private func markup(_ s: NSTextStorage, _ r: NSRange) {
        guard r.location >= 0, r.length > 0, NSMaxRange(r) <= s.length else { return }
        s.addAttributes([.foregroundColor: Theme.tertiary, .unspoolMarkup: true], range: r)
    }

    /// Adds a trait run by run, so styles stack: *italic with **bold** inside* keeps the bold.
    private func convert(_ s: NSTextStorage, _ r: NSRange, trait: NSFontTraitMask) {
        s.enumerateAttribute(.font, in: r) { value, run, _ in
            let current = value as? NSFont ?? self.baseFont
            let converted = NSFontManager.shared.convert(current, toHaveTrait: trait)
            if trait == .italicFontMask, !NSFontManager.shared.traits(of: converted).contains(.italicFontMask) {
                s.addAttribute(.obliqueness, value: 0.15, range: run)
            } else {
                s.addAttribute(.font, value: converted, range: run)
            }
        }
    }
}

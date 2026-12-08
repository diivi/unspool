import UIKit

/// Formatting that writes markdown, like the Mac's Format menu: wrap the selection in ** * ~~ `,
/// or set line prefixes (# ## ### - - [ ] >). Each one toggles.
extension EditorController {
    enum Format: CaseIterable {
        case h1, h2, h3, body, bold, italic, strike, code, quote, list, checklist

        var title: String {
            switch self {
            case .h1: "Heading 1"
            case .h2: "Heading 2"
            case .h3: "Heading 3"
            case .body: "Body"
            case .bold: "Bold"
            case .italic: "Italic"
            case .strike: "Strikethrough"
            case .code: "Code"
            case .quote: "Quote"
            case .list: "List"
            case .checklist: "Checklist"
            }
        }

        var symbol: String {
            switch self {
            case .h1: "textformat.size.larger"
            case .h2: "textformat.size"
            case .h3: "textformat.size.smaller"
            case .body: "textformat"
            case .bold: "bold"
            case .italic: "italic"
            case .strike: "strikethrough"
            case .code: "chevron.left.forwardslash.chevron.right"
            case .quote: "text.quote"
            case .list: "list.bullet"
            case .checklist: "checklist"
            }
        }
    }

    func apply(_ f: Format) {
        switch f {
        case .h1: setLinePrefix("# ", strip: Self.headingPrefix)
        case .h2: setLinePrefix("## ", strip: Self.headingPrefix)
        case .h3: setLinePrefix("### ", strip: Self.headingPrefix)
        case .body: setLinePrefix("", strip: Self.headingPrefix)
        case .bold: toggleWrap("**")
        case .italic: toggleWrap("*")
        case .strike: toggleWrap("~~")
        case .code: toggleWrap("`")
        case .quote: setLinePrefix("> ", strip: Self.quotePrefix)
        case .list: setLinePrefix("- ", strip: Self.listPrefix)
        case .checklist: setLinePrefix("- [ ] ", strip: Self.listPrefix)
        }
    }

    nonisolated(unsafe) private static let headingPrefix = try! NSRegularExpression(pattern: #"^#{1,6} "#)
    nonisolated(unsafe) private static let listPrefix = try! NSRegularExpression(pattern: #"^(?:[-*+] \[[ xX]\] |[-*+] |\d+\. )"#)
    nonisolated(unsafe) private static let quotePrefix = try! NSRegularExpression(pattern: #"^> ?"#)

    private func plain(_ s: String) -> NSAttributedString { NSAttributedString(string: s, attributes: styler.baseAttributes) }

    func toggleWrap(_ open: String, _ close: String? = nil) {
        let close = close ?? open
        let ns = storage.string as NSString
        var r = textView.selectedRange
        let o = (open as NSString).length, c = (close as NSString).length
        while r.length > 0, let ch = Unicode.Scalar(ns.character(at: r.location)), CharacterSet.whitespacesAndNewlines.contains(ch) {
            r = NSRange(location: r.location + 1, length: r.length - 1)
        }
        while r.length > 0, let ch = Unicode.Scalar(ns.character(at: NSMaxRange(r) - 1)), CharacterSet.whitespacesAndNewlines.contains(ch) {
            r.length -= 1
        }
        func text(_ range: NSRange) -> String? {
            range.location >= 0 && NSMaxRange(range) <= ns.length ? ns.substring(with: range) : nil
        }
        func isMarker(before loc: Int) -> Bool {
            guard text(NSRange(location: loc - o, length: o)) == open else { return false }
            return open != "*" || text(NSRange(location: loc - o - 1, length: 1)) != "*" || text(NSRange(location: loc - 3, length: 3)) == "***"
        }
        func isMarker(after loc: Int) -> Bool {
            guard text(NSRange(location: loc, length: c)) == close else { return false }
            return close != "*" || text(NSRange(location: loc + c, length: 1)) != "*" || text(NSRange(location: loc, length: 3)) == "***"
        }
        if isMarker(before: r.location), isMarker(after: NSMaxRange(r)) {
            let outer = NSRange(location: r.location - o, length: r.length + o + c)
            replace(outer, with: storage.attributedSubstring(from: r), select: NSRange(location: outer.location, length: r.length))
            return
        }
        if r.length >= o + c, text(NSRange(location: r.location, length: o)) == open,
           text(NSRange(location: NSMaxRange(r) - c, length: c)) == close {
            let inner = NSRange(location: r.location + o, length: r.length - o - c)
            replace(r, with: storage.attributedSubstring(from: inner), select: NSRange(location: r.location, length: inner.length))
            return
        }
        let out = NSMutableAttributedString(attributedString: plain(open))
        out.append(storage.attributedSubstring(from: r))
        out.append(plain(close))
        replace(r, with: out, select: NSRange(location: r.location + o, length: r.length))
    }

    func setLinePrefix(_ prefix: String, strip: NSRegularExpression) {
        let ns = storage.string as NSString
        let selection = textView.selectedRange
        let range = ns.paragraphRange(for: selection)
        var lines: [NSRange] = []
        ns.enumerateSubstrings(in: range, options: [.byParagraphs, .substringNotRequired]) { _, r, _, _ in lines.append(r) }
        if lines.isEmpty { lines = [NSRange(location: range.location, length: 0)] }
        let allHave = !prefix.isEmpty && lines.allSatisfy { ns.substring(with: $0).hasPrefix(prefix) }
        let result = NSMutableAttributedString()
        var cursor = range.location
        var caretShift = 0
        for (i, line) in lines.enumerated() {
            if line.location > cursor { result.append(storage.attributedSubstring(from: NSRange(location: cursor, length: line.location - cursor))) }
            let s = ns.substring(with: line)
            let existing = strip.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))?.range.length ?? 0
            let body = storage.attributedSubstring(from: NSRange(location: line.location + existing, length: line.length - existing))
            let isBlank = body.string.trimmingCharacters(in: .whitespaces).isEmpty && lines.count > 1
            let newPrefix = allHave || isBlank ? "" : prefix
            result.append(plain(newPrefix))
            result.append(body)
            if i == 0 { caretShift = (newPrefix as NSString).length - existing }
            cursor = NSMaxRange(line)
        }
        if NSMaxRange(range) > cursor { result.append(storage.attributedSubstring(from: NSRange(location: cursor, length: NSMaxRange(range) - cursor))) }
        let select: NSRange
        if selection.length == 0 {
            select = NSRange(location: max(range.location, selection.location + caretShift), length: 0)
        } else {
            var length = result.length
            if result.string.hasSuffix("\n") { length -= 1 }
            select = NSRange(location: range.location, length: max(0, length))
        }
        replace(range, with: result, select: select)
    }
}

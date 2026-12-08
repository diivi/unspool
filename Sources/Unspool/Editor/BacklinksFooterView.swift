import AppKit
import UnspoolCore

/// Under the text, like a reference section, folded by default into one faint line
/// ("5 linked · 3 similar ›"). Unfolded: numbered sources (the notes that link here, each with the
/// sentence that does) and one "Similar" line of notes sharing tags, links or people.
final class BacklinksFooterView: NSView {
    struct Row {
        let name: String
        let date: Date
        /// The quoted sentence, and where this note's name sits in it.
        let quote: NSAttributedString?
    }

    var onOpen: ((String) -> Void)?
    /// Folded or unfolded: the editor makes room for the new height.
    var onToggle: (() -> Void)?
    private var last: (title: String, sources: [EntryMeta], related: [RelatedNote], target: String, width: CGFloat)?
    private let stack = NSStackView()
    private(set) var contentHeight: CGFloat = 0
    private var signature = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var cursorArea: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorArea { removeTrackingArea(cursorArea) }
        let a = NSTrackingArea(rect: bounds, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(a)
        cursorArea = a
    }
    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    /// Rebuilds only when the set of linking entries (or their edit times) changed.
    func update(title: String, sources: [EntryMeta], related: [RelatedNote], target: String, width: CGFloat) {
        let sig = title + "|" + target + "|" + sources.map { "\($0.url.path)@\($0.updated.timeIntervalSince1970)" }.joined(separator: ",")
            + "|" + related.map { "\($0.meta.url.path)@\($0.meta.updated.timeIntervalSince1970):\($0.reasons.joined())" }.joined(separator: ",")
        last = (title, sources, related, target, width)
        if sig == signature { relayout(width: width); return }
        signature = sig
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !sources.isEmpty || !related.isEmpty else { contentHeight = 0; isHidden = true; return }
        isHidden = false

        // "5 linked · 3 similar ›": the whole footer, folded.
        let open = Settings.footerOpen
        var parts: [String] = []
        if !sources.isEmpty {
            let n = sources.count
            switch title {
            case "Mentioned in": parts.append(n == 1 ? "1 mention" : "\(n) mentions")
            case "Days done": parts.append(n == 1 ? "1 day done" : "\(n) days done")
            case "Logged": parts.append(n == 1 ? "1 day logged" : "\(n) days logged")
            default: parts.append("\(n) linked")
            }
        }
        if !related.isEmpty { parts.append("\(related.count) similar") }
        let summary = BarButton(parts.joined(separator: " · "), trailingSymbol: open ? "chevron.down" : "chevron.right",
                                target: self, action: #selector(toggle(_:)))
        summary.fontSize = 12
        summary.refresh()
        summary.toolTip = open ? "Hide" : "Show what links here and similar notes"
        // The button pads its title; pull it left so the words line up with the note's text
        // (measured: -1.5 puts its first letter on the same column as the page's).
        let holder = NSView()
        summary.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(summary)
        NSLayoutConstraint.activate([
            summary.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: -1.5),
            summary.topAnchor.constraint(equalTo: holder.topAnchor),
            summary.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            holder.trailingAnchor.constraint(equalTo: summary.trailingAnchor, constant: -5),
        ])
        stack.addArrangedSubview(holder)
        guard open else { relayout(width: width); return }
        stack.setCustomSpacing(18, after: holder)

        if !sources.isEmpty {
            addHeader(title.uppercased(), count: sources.count)
            // A habit's days are mostly just its tag, so their own first lines say more.
            let habit = title == "Days done" || title == "Logged"
            let rows = sources.sorted { $0.created > $1.created }.prefix(30).map { meta in
                Row(name: meta.name, date: meta.created,
                    quote: habit ? Self.plainQuote(meta.preview) : Self.quote(in: meta.url, mentioning: target))
            }
            for (i, row) in rows.enumerated() {
                let v = rowView(row, number: i + 1)
                stack.addArrangedSubview(v)
                stack.setCustomSpacing(10, after: v)
            }
            if sources.count > rows.count {
                let more = NSTextField(labelWithString: "and \(sources.count - rows.count) more")
                more.font = NSFont.systemFont(ofSize: 12)
                more.textColor = Theme.secondary
                stack.addArrangedSubview(more)
            }
        }
        if !related.isEmpty {
            if let last = stack.arrangedSubviews.last, last !== holder { stack.setCustomSpacing(22, after: last) }
            stack.addArrangedSubview(seeAlso(related, width: width))
        }
        relayout(width: width)
    }

    private func addHeader(_ text: String, count: Int) {
        let header = NSTextField(labelWithString: "")
        let s = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: Theme.secondary, .kern: 0.6,
        ])
        s.append(NSAttributedString(string: "  \(count)", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Theme.tertiary]))
        header.attributedStringValue = s
        stack.addArrangedSubview(header)
        stack.setCustomSpacing(14, after: header)
    }

    /// "SIMILAR  Packing List · Maya Iyer · +2": as many as fit on one line; why each is related
    /// shows on hover.
    private func seeAlso(_ related: [RelatedNote], width: CGFloat) -> NSView {
        let label = NSTextField(labelWithString: "")
        label.toolTip = "Notes that share tags, links or people with this one"
        label.attributedStringValue = NSAttributedString(string: "SIMILAR", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: Theme.secondary, .kern: 0.6,
        ])
        var views: [NSView] = [label]
        var used = label.fittingSize.width + 10
        for (i, r) in related.enumerated() {
            let b = BarButton(r.meta.name, target: self, action: #selector(openRow(_:)))
            b.fontSize = 13
            b.refresh()
            b.identifier = NSUserInterfaceItemIdentifier(r.meta.name)
            b.toolTip = r.reasons.prefix(3).joined(separator: " · ")
            let dot = NSTextField(labelWithString: "·")
            dot.textColor = Theme.tertiary
            let w = b.fittingSize.width + (i > 0 ? dot.fittingSize.width + 8 : 0)
            if used + w > width - 30 {
                let more = NSTextField(labelWithString: "+\(related.count - i)")
                more.font = NSFont.systemFont(ofSize: 12)
                more.textColor = Theme.tertiary
                views.append(more)
                break
            }
            if i > 0 { views.append(dot) }
            views.append(b)
            used += w
        }
        let row = NSStackView(views: views)
        row.spacing = 4
        row.setCustomSpacing(10, after: label)
        row.alignment = .firstBaseline
        return row
    }

    func clear() {
        signature = ""
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        contentHeight = 0
        isHidden = true
    }

    private func relayout(width: CGFloat) {
        for v in stack.arrangedSubviews { (v as? NSTextField)?.preferredMaxLayoutWidth = width }
        // Quotes sit indented after the number.
        for case let quote as NSTextField in allSubviews(of: stack) where quote.identifier?.rawValue == "quote" {
            quote.preferredMaxLayoutWidth = max(100, width - 26)
        }
        setFrameSize(NSSize(width: width, height: frame.height))
        layoutSubtreeIfNeeded()
        contentHeight = isHidden ? 0 : ceil(stack.fittingSize.height)
        setFrameSize(NSSize(width: width, height: contentHeight))
    }

    private func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }

    /// "1.  Flight Booked · 5 Dec" over the quoted sentence, both indented after the number.
    private func rowView(_ row: Row, number: Int) -> NSView {
        let num = NSTextField(labelWithString: "\(number).")
        num.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        num.textColor = Theme.tertiary
        num.alignment = .right
        num.translatesAutoresizingMaskIntoConstraints = false
        num.widthAnchor.constraint(equalToConstant: 18).isActive = true

        let name = BarButton(row.name, target: self, action: #selector(openRow(_:)))
        name.fontSize = 13
        name.refresh()
        name.identifier = NSUserInterfaceItemIdentifier(row.name)
        let date = NSTextField(labelWithString: "·  " + row.date.formatted(.dateTime.day().month(.abbreviated)
            .year(Calendar.current.isDate(row.date, equalTo: Date(), toGranularity: .year) ? .omitted : .defaultDigits)))
        date.font = NSFont.systemFont(ofSize: 11)
        date.textColor = Theme.tertiary
        let top = NSStackView(views: [num, name, date])
        top.spacing = 8
        top.alignment = .firstBaseline

        let col = NSStackView(views: [top])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 1
        if let quote = row.quote, quote.length > 0 {
            let q = NSTextField(wrappingLabelWithString: "")
            q.attributedStringValue = quote
            q.maximumNumberOfLines = 2
            q.lineBreakMode = .byTruncatingTail
            q.identifier = NSUserInterfaceItemIdentifier("quote")
            let indent = NSStackView(views: [q])
            indent.edgeInsets = NSEdgeInsets(top: 0, left: 26, bottom: 0, right: 0)
            col.addArrangedSubview(indent)
        }
        return col
    }

    @objc private func toggle(_ sender: Any?) {
        Settings.footerOpen.toggle()
        signature = ""
        if let l = last { update(title: l.title, sources: l.sources, related: l.related, target: l.target, width: l.width) }
        onToggle?()
    }

    @objc private func openRow(_ sender: NSButton) {
        if let name = sender.identifier?.rawValue { onOpen?(name) }
    }

    private static var quoteAttributes: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 2
        return [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: Theme.tertiary, .paragraphStyle: p]
    }

    /// About `limit` characters of `text` around `marker`, with … where it was cut.
    private static func trim(_ text: String, around marker: String, to limit: Int) -> String {
        guard let r = text.range(of: marker) else { return String(text.prefix(limit - 1)) + "…" }
        let at = text.distance(from: text.startIndex, to: r.lowerBound)
        let start = max(0, min(at - limit / 3, text.count - limit))
        var out = String(text.dropFirst(start).prefix(limit))
        if start > 0 { out = "…" + out.drop(while: { $0 != " " }).trimmingCharacters(in: .whitespaces) }
        if start + limit < text.count { out = String(out[..<(out.lastIndex(of: " ") ?? out.endIndex)]) + "…" }
        return out
    }

    static func plainQuote(_ text: String) -> NSAttributedString? {
        text.isEmpty ? nil : NSAttributedString(string: text, attributes: quoteAttributes)
    }

    nonisolated(unsafe) private static let linkRegex = try! NSRegularExpression(pattern: #"!?\[\[([^\]\|\n]+)(?:\|([^\]\n]+))?\]\]"#)

    /// The sentence in `url` that links to `target`, in curly quotes, markdown stripped, the link
    /// shown as plain text with this note's name highlighted.
    static func quote(in url: URL, mentioning target: String) -> NSAttributedString? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let (_, body) = FrontmatterCodec.split(text)
        let key = LinkParser.key(target)
        let open = "\u{E000}", close = "\u{E001}"
        for raw in body.split(separator: "\n") {
            let line = String(raw)
            guard line.contains("[[") else { continue }
            let ns = line as NSString
            var hit = false
            var out = ""
            var last = 0
            for m in linkRegex.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let name = ns.substring(with: m.range(at: 1))
                let shown = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : name
                if LinkParser.key(name) == key { hit = true; out += open + shown + close } else { out += shown }
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last)
            guard hit else { continue }
            // Markdown that reads as noise in a quote.
            var clean = out.replacingOccurrences(of: #"^\s*(?:[-*+]\s+(?:\[[ xX]\]\s+)?|\d+[.)]\s+|>\s*|#{1,6}\s+)"#, with: "", options: .regularExpression)
            clean = clean.replacingOccurrences(of: #"\*\*|__|~~|`"#, with: "", options: .regularExpression)
            clean = clean.replacingOccurrences(of: #"(?<![\w*])\*(?!\s)|(?<!\s)\*(?![\w*])"#, with: "", options: .regularExpression)
            // Just the sentence with the link, unless the line is short anyway.
            var sentence = clean
            if clean.count > 140 {
                var pos = clean.startIndex
                for part in clean.split(omittingEmptySubsequences: false, whereSeparator: { ".!?".contains($0) }) {
                    let end = clean.index(pos, offsetBy: part.count)
                    let withMark = end < clean.endIndex ? clean.index(after: end) : end
                    if part.contains(open) { sentence = String(clean[pos..<withMark]).trimmingCharacters(in: .whitespaces); break }
                    pos = withMark
                }
            }
            if sentence.count > 120 { sentence = Self.trim(sentence, around: open, to: 120) }
            let result = NSMutableAttributedString(string: "“", attributes: quoteAttributes)
            var rest = Substring(sentence.trimmingCharacters(in: .whitespaces))
            while let s = rest.range(of: open) {
                result.append(NSAttributedString(string: String(rest[..<s.lowerBound]), attributes: quoteAttributes))
                rest = rest[s.upperBound...]
                let e = rest.range(of: close) ?? (rest.endIndex..<rest.endIndex)
                var strong = quoteAttributes
                strong[.foregroundColor] = Theme.secondary
                result.append(NSAttributedString(string: String(rest[..<e.lowerBound]), attributes: strong))
                rest = rest[e.upperBound...]
            }
            result.append(NSAttributedString(string: String(rest) + "”", attributes: quoteAttributes))
            return result
        }
        return nil
    }
}

import AppKit

/// Formatting that writes markdown: wrap the selection in ** * ~~ ` [[ ]], or set line
/// prefixes (# ## ### - - [ ] >). Each command toggles: run it again to undo the style.
/// Edits go through the text view, so they're one undo step and keep inline attachments.
extension EditorViewController {
    @objc func formatBold(_ sender: Any?) { toggleWrap("**") }
    @objc func formatItalic(_ sender: Any?) { toggleWrap("*") }
    @objc func formatStrike(_ sender: Any?) { toggleWrap("~~") }
    @objc func formatCode(_ sender: Any?) { toggleWrap("`") }
    @objc func formatUnderline(_ sender: Any?) { toggleWrap("<u>", "</u>") }
    /// Tag: 0 yellow (==text==), then pink, green, blue, purple (<mark class="…">).
    @objc func formatHighlight(_ sender: Any?) {
        let tag = (sender as? NSMenuItem)?.tag ?? (sender as? NSButton)?.tag ?? 0
        let color = Theme.highlightColors[min(max(tag, 0), Theme.highlightColors.count - 1)]
        if color == "yellow" { toggleWrap("==") } else { toggleWrap("<mark class=\"\(color)\">", "</mark>") }
    }
    @objc func formatLink(_ sender: Any?) { toggleWrap("[[", "]]") }

    /// Tag 1–3: heading level; 0: body text.
    @objc func formatHeading(_ sender: Any?) {
        let level = (sender as? NSMenuItem)?.tag ?? (sender as? NSButton)?.tag ?? 0
        setLinePrefix(level == 0 ? "" : String(repeating: "#", count: level) + " ", strip: Self.headingPrefix)
    }
    @objc func formatList(_ sender: Any?) { setLinePrefix("- ", strip: Self.listPrefix) }
    @objc func formatChecklist(_ sender: Any?) { setLinePrefix("- [ ] ", strip: Self.listPrefix) }
    @objc func formatQuote(_ sender: Any?) { setLinePrefix("> ", strip: Self.quotePrefix) }

    nonisolated(unsafe) private static let headingPrefix = try! NSRegularExpression(pattern: #"^#{1,6} "#)
    nonisolated(unsafe) private static let listPrefix = try! NSRegularExpression(pattern: #"^(?:[-*+] \[[ xX]\] |[-*+] |\d+\. )"#)
    nonisolated(unsafe) private static let quotePrefix = try! NSRegularExpression(pattern: #"^> ?"#)

    private func attributed(_ s: String) -> NSAttributedString {
        NSAttributedString(string: s, attributes: styler.baseAttributes)
    }

    private func toggleWrap(_ open: String, _ close: String? = nil) {
        guard let storage = textView.textStorage else { return }
        view.window?.makeFirstResponder(textView)
        let close = close ?? open
        let ns = storage.string as NSString
        var r = textView.selectedRange()
        let o = (open as NSString).length, c = (close as NSString).length

        // Markdown wants markers hugging the text: leave edge spaces and the line break outside.
        while r.length > 0, let ch = Unicode.Scalar(ns.character(at: r.location)), CharacterSet.whitespacesAndNewlines.contains(ch) {
            r = NSRange(location: r.location + 1, length: r.length - 1)
        }
        while r.length > 0, let ch = Unicode.Scalar(ns.character(at: NSMaxRange(r) - 1)), CharacterSet.whitespacesAndNewlines.contains(ch) {
            r.length -= 1
        }
        func text(_ range: NSRange) -> String? {
            range.location >= 0 && NSMaxRange(range) <= ns.length ? ns.substring(with: range) : nil
        }
        // "*" must not eat half of a "**".
        func isMarker(before loc: Int) -> Bool {
            guard text(NSRange(location: loc - o, length: o)) == open else { return false }
            return open != "*" || text(NSRange(location: loc - o - 1, length: 1)) != "*" || text(NSRange(location: loc - 3, length: 3)) == "***"
        }
        func isMarker(after loc: Int) -> Bool {
            guard text(NSRange(location: loc, length: c)) == close else { return false }
            return close != "*" || text(NSRange(location: loc + c, length: 1)) != "*" || text(NSRange(location: loc, length: 3)) == "***"
        }

        // Already styled with markers just outside the selection: remove them.
        if isMarker(before: r.location), isMarker(after: NSMaxRange(r)) {
            let outer = NSRange(location: r.location - o, length: r.length + o + c)
            textView.replace(outer, with: storage.attributedSubstring(from: r), selectAfter: false)
            textView.setSelectedRange(NSRange(location: outer.location, length: r.length))
            return
        }
        // Selection includes the markers: remove them.
        if r.length >= o + c, text(NSRange(location: r.location, length: o)) == open,
           text(NSRange(location: NSMaxRange(r) - c, length: c)) == close {
            let inner = NSRange(location: r.location + o, length: r.length - o - c)
            textView.replace(r, with: storage.attributedSubstring(from: inner), selectAfter: false)
            textView.setSelectedRange(NSRange(location: r.location, length: inner.length))
            return
        }
        // Add. With nothing selected, the caret lands between the markers.
        let out = NSMutableAttributedString(attributedString: attributed(open))
        out.append(storage.attributedSubstring(from: r))
        out.append(attributed(close))
        textView.replace(r, with: out, selectAfter: false)
        textView.setSelectedRange(NSRange(location: r.location + o, length: r.length))
    }

    /// Sets `prefix` on every line of the selection, replacing whatever `strip` matches.
    /// If every line already has exactly `prefix`, it's removed instead (toggle).
    private func setLinePrefix(_ prefix: String, strip: NSRegularExpression) {
        guard let storage = textView.textStorage else { return }
        view.window?.makeFirstResponder(textView)
        let ns = storage.string as NSString
        let selection = textView.selectedRange()
        let range = ns.paragraphRange(for: selection)
        var lines: [NSRange] = []
        ns.enumerateSubstrings(in: range, options: [.byParagraphs, .substringNotRequired]) { _, r, _, _ in lines.append(r) }
        if lines.isEmpty { lines = [NSRange(location: range.location, length: 0)] }

        let allHave = !prefix.isEmpty && lines.allSatisfy { ns.substring(with: $0).hasPrefix(prefix) }
        let result = NSMutableAttributedString()
        var cursor = range.location
        var caretShift = 0
        for (i, line) in lines.enumerated() {
            // Text between lines (the line breaks) is kept as is.
            if line.location > cursor { result.append(storage.attributedSubstring(from: NSRange(location: cursor, length: line.location - cursor))) }
            let s = ns.substring(with: line)
            let existing = strip.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))?.range.length ?? 0
            let body = storage.attributedSubstring(from: NSRange(location: line.location + existing, length: line.length - existing))
            let isBlank = body.string.trimmingCharacters(in: .whitespaces).isEmpty && lines.count > 1
            let newPrefix = allHave || isBlank ? "" : prefix
            result.append(attributed(newPrefix))
            result.append(body)
            if i == 0 { caretShift = (newPrefix as NSString).length - existing }
            cursor = NSMaxRange(line)
        }
        if NSMaxRange(range) > cursor { result.append(storage.attributedSubstring(from: NSRange(location: cursor, length: NSMaxRange(range) - cursor))) }

        textView.replace(range, with: result, selectAfter: false)
        if selection.length == 0 {
            textView.setSelectedRange(NSRange(location: max(range.location, selection.location + caretShift), length: 0))
        } else {
            var length = result.length
            if result.string.hasSuffix("\n") { length -= 1 }
            textView.setSelectedRange(NSRange(location: range.location, length: max(0, length)))
        }
    }
}

/// The little bar that floats above a mouse selection: H1 H2 H3 · B I S <> · list quote link.
final class FormatBar: NSView {
    private let stack = NSStackView()

    init(target: AnyObject) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        shadow = NSShadow()
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -2)

        func text(_ t: String, _ action: Selector, tag: Int = 0, tip: String) -> NSView {
            let b = BarButton(t, target: target, action: action)
            b.fontSize = 13
            b.tag = tag
            b.toolTip = tip
            b.refresh()
            return b
        }
        func symbol(_ name: String, _ action: Selector, tip: String) -> NSView {
            BarButton(tip, symbol: name, target: target, action: action)
        }
        func divider() -> NSView {
            let v = NSBox()
            v.boxType = .separator
            v.widthAnchor.constraint(equalToConstant: 1).isActive = true
            v.heightAnchor.constraint(equalToConstant: 16).isActive = true
            return v
        }
        typealias E = EditorViewController
        let views: [NSView] = [
            text("H1", #selector(E.formatHeading(_:)), tag: 1, tip: "Heading 1 (⌘1)"),
            text("H2", #selector(E.formatHeading(_:)), tag: 2, tip: "Heading 2 (⌘2)"),
            text("H3", #selector(E.formatHeading(_:)), tag: 3, tip: "Heading 3 (⌘3)"),
            divider(),
            symbol("bold", #selector(E.formatBold(_:)), tip: "Bold (⌘B)"),
            symbol("italic", #selector(E.formatItalic(_:)), tip: "Italic (⌘I)"),
            symbol("underline", #selector(E.formatUnderline(_:)), tip: "Underline (⌘U)"),
            symbol("strikethrough", #selector(E.formatStrike(_:)), tip: "Strikethrough (⌘⇧X)"),
            symbol("highlighter", #selector(E.formatHighlight(_:)), tip: "Highlight (⌘⇧H)"),
            symbol("chevron.left.forwardslash.chevron.right", #selector(E.formatCode(_:)), tip: "Code (⌘⇧C)"),
            divider(),
            symbol("list.bullet", #selector(E.formatList(_:)), tip: "List (⌘⇧8)"),
            symbol("text.quote", #selector(E.formatQuote(_:)), tip: "Quote (⌘')"),
            symbol("link", #selector(E.formatLink(_:)), tip: "Link (⌘L)"),
        ]
        views.forEach(stack.addArrangedSubview)
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 34),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.card.cgColor
        layer?.borderColor = Theme.cardBorder.cgColor
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    private var cursorArea: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorArea { removeTrackingArea(cursorArea) }
        let a = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(a)
        cursorArea = a
    }
    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
    // Clicks on the bar shouldn't fall through to the text underneath.
    override func mouseDown(with event: NSEvent) {}
}

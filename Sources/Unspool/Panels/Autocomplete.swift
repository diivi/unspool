import AppKit
import UnspoolCore

/// `[[` suggests any note, `@` suggests people (or creates one) and inserts `[[Name]]`,
/// `#` suggests tags you already use.
/// The editor keeps focus; arrow keys, Return, Tab and Esc are routed here while open.
@MainActor
final class Autocomplete {
    enum Trigger { case link, mention, tag }

    private unowned let editor: EditorViewController
    private var trigger: Trigger?
    /// Index of the first query character (just after `[[` or `@`).
    private var start = 0
    private var panel: PickerPanel?
    /// A session the user closed with Esc: don't reopen it while still typing in it.
    private var suppressed: Int?

    init(editor: EditorViewController) {
        self.editor = editor
    }

    private var textView: EditorTextView { editor.textView }

    var isActive: Bool { trigger != nil }

    func textDidChange() {
        let ns = textView.string as NSString
        let caret = textView.selectedRange().location
        // "[[Wayanad]]" closed by hand (typing "]" closes the list): make the note, as "New note" would.
        if NSApp.currentEvent?.type == .keyDown { createTypedLinkTarget(ns, caret) }
        // Typing or backspacing into "@name" or an unclosed "[[name" (re)opens suggestions,
        // not just typing the trigger itself.
        if trigger == nil, NSApp.currentEvent?.type == .keyDown, caret <= ns.length {
            if let (t, s) = Self.context(in: ns, caret: caret) {
                if s != suppressed {
                    trigger = t
                    start = s
                    suppressed = nil
                }
            } else {
                suppressed = nil
            }
        }
        update()
    }

    /// The trigger and query start the caret is in, if any.
    private static func context(in ns: NSString, caret: Int) -> (Trigger, Int)? {
        let lineStart = ns.lineRange(for: NSRange(location: caret, length: 0)).location
        let lowest = max(lineStart, caret - 61)
        // Unclosed [[ on this line, with no brackets between it and the caret.
        var i = caret - 1
        while i >= lowest {
            let c = ns.character(at: i)
            if c == 93 /* ] */ { break }
            if c == 91 /* [ */ {
                if i >= 1, ns.character(at: i - 1) == 91, !(i >= 2 && ns.character(at: i - 2) == 33 /* ! */) {
                    return (.link, i + 1)
                }
                break
            }
            i -= 1
        }
        // # at a tag boundary, followed by at least one tag character up to the caret.
        i = caret - 1
        while i >= lowest {
            let c = ns.character(at: i)
            if c == 35 /* # */ {
                guard i < caret - 1 else { break }
                let before: unichar = i > 0 ? ns.character(at: i - 1) : 32
                return isTagBoundary(before) ? (.tag, i + 1) : nil
            }
            guard isTagChar(c) else { break }
            i -= 1
        }
        // @ at a word boundary, followed by one word (no spaces) up to the caret.
        i = caret - 1
        while i >= lowest {
            let c = ns.character(at: i)
            if c == 64 /* @ */ {
                return i == 0 || isBoundary(ns.character(at: i - 1)) ? (.mention, i + 1) : nil
            }
            if let scalar = Unicode.Scalar(c), CharacterSet.whitespacesAndNewlines.contains(scalar) || c == 91 || c == 93 { return nil }
            i -= 1
        }
        return nil
    }

    private func createTypedLinkTarget(_ ns: NSString, _ caret: Int) {
        guard caret >= 5, caret <= ns.length, ns.substring(with: NSRange(location: caret - 2, length: 2)) == "]]" else { return }
        let line = ns.lineRange(for: NSRange(location: caret - 1, length: 0))
        let before = ns.substring(with: NSRange(location: line.location, length: caret - 2 - line.location))
        guard let open = before.range(of: "[[", options: .backwards) else { return }
        let inside = String(before[open.upperBound...])
        guard !inside.isEmpty, !inside.contains("[") , !inside.contains("]") else { return }
        let target = inside.split(separator: "|", maxSplits: 1).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !target.isEmpty, editor.vault.entry(named: target) == nil else { return }
        editor.host?.createNote(named: target)
    }

    func selectionDidChange() {
        guard trigger != nil else { return }
        let caret = textView.selectedRange()
        if caret.length > 0 || caret.location < start { dismiss() }
    }

    /// What may come before a tag's # (mirrors TagParser).
    private static func isTagBoundary(_ c: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(c) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar) || "([{,;:\"'".unicodeScalars.contains(scalar)
    }

    private static func isTagChar(_ c: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(c) else { return false }
        return CharacterSet.alphanumerics.contains(scalar) || c == 95 || c == 45 || c == 47  // _ - /
    }

    private static func isBoundary(_ c: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(c) else { return true }
        return CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.punctuationCharacters.contains(scalar)
    }

    private func update() {
        guard let trigger else { return }
        let ns = textView.string as NSString
        let caret = textView.selectedRange().location
        guard caret >= start, caret <= ns.length else { dismiss(); return }
        let query = ns.substring(with: NSRange(location: start, length: caret - start))
        if query.contains("\n") || query.contains("[") || query.contains("]") || query.count > 60 { dismiss(); return }
        if trigger == .mention, query.hasPrefix(" ") { dismiss(); return }
        if trigger == .tag {
            guard !query.isEmpty, query.utf16.allSatisfy(Self.isTagChar) else { dismiss(); return }
            let items = tagCandidates(query)
            guard !items.isEmpty else { panel?.dismiss(); panel = nil; return }
            let p = panel ?? makePanel()
            p.setItems(items, preselect: true)
            guard let window = textView.window else { return }
            p.show(at: textView.firstRect(forCharacterRange: NSRange(location: caret, length: 0), actualRange: nil), parent: window)
            return
        }

        var items = candidates(query, trigger)
        let hasMatch = !items.isEmpty
        if trigger == .mention {
            // "@home tonight" is prose, not a person: give up once a space leaves nothing to match.
            if !hasMatch, query.contains(" ") { dismiss(); return }
            let exact = items.contains { LinkParser.key($0.title) == LinkParser.key(query) }
            let clean = Vault.sanitize(query)
            if !clean.isEmpty, !exact {
                items.append(PickerItem(title: "New person “\(clean)”", subtitle: "Creates People/\(clean).md",
                                        symbol: "person.badge.plus", payload: .createPerson(clean)))
            }
        }
        // @ and [[ are deliberate: the first suggestion, a new person or note included, is what Return takes
        // (Escape closes the list for a plain new line).
        let preselect = true
        if trigger == .link {
            let clean = Vault.sanitize(query)
            let exact = items.contains { LinkParser.key($0.title) == LinkParser.key(query) }
            if !clean.isEmpty, !exact {
                items.append(PickerItem(title: "New note “\(clean)”", subtitle: "Makes it now, in the sidebar",
                                        symbol: "doc.badge.plus", payload: .createNote(clean)))
            }
        }
        guard !items.isEmpty else { panel?.dismiss(); return }

        let p = panel ?? makePanel()
        p.setItems(items, preselect: preselect)
        guard let window = textView.window else { return }
        let rect = textView.firstRect(forCharacterRange: NSRange(location: caret, length: 0), actualRange: nil)
        p.show(at: rect, parent: window)
    }

    private func candidates(_ query: String, _ trigger: Trigger) -> [PickerItem] {
        let current = editor.entry.url
        let pool = editor.vault.entries.filter { (trigger == .link || $0.kind == .person) && $0.url != current }
        return Fuzzy.rank(pool, query: query, limit: 8).map { meta in
            PickerItem(title: meta.name,
                       subtitle: meta.kind == .person ? "Person" : meta.updated.formatted(date: .abbreviated, time: .omitted),
                       symbol: meta.kind == .person ? "person" : "doc.text", payload: .entry(meta.url))
        }
    }

    /// Tags in use whose name (or a nested part of it) starts with the query, most used first.
    private func tagCandidates(_ query: String) -> [PickerItem] {
        let q = TagParser.key(query)
        let matches = editor.vault.tagCounts().filter { t in
            t.key.hasPrefix(q) || t.key.split(separator: "/").contains { $0.hasPrefix(q) }
        }
        let ranked = matches.sorted { a, b in
            let pa = a.key.hasPrefix(q), pb = b.key.hasPrefix(q)
            return pa != pb ? pa : a.count != b.count ? a.count > b.count : a.key < b.key
        }
        return ranked.prefix(8).map { t in
            PickerItem(title: "#" + t.name, subtitle: t.count == 1 ? "1 note" : "\(t.count) notes", symbol: "number", payload: .text(t.name))
        }
    }

    private func makePanel() -> PickerPanel {
        let p = PickerPanel(placeholder: nil, width: 300)
        p.onChoose = { [weak self] item in self?.choose(item) }
        panel = p
        return p
    }

    /// Returns true when the key was used by the open list.
    func handle(_ selector: Selector) -> Bool {
        guard trigger != nil, let panel, panel.isVisible else {
            if trigger != nil, selector == #selector(NSResponder.cancelOperation(_:)) { suppressed = start; dismiss(); return true }
            return false
        }
        switch selector {
        case #selector(NSResponder.moveUp(_:)): panel.moveSelection(-1); return true
        case #selector(NSResponder.moveDown(_:)): panel.moveSelection(1); return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            // "#idea⏎" when #idea already exists: that's a finished tag, make the new line.
            if trigger == .tag, selector == #selector(NSResponder.insertNewline(_:)), let i = panel.selectedIndex,
               i < panel.items.count, TagParser.key(panel.items[i].title) == "#" + TagParser.key(currentQuery) {
                dismiss()
                return false
            }
            if panel.chooseSelected() { return true }
            dismiss()
            return false
        case #selector(NSResponder.cancelOperation(_:)): suppressed = start; dismiss(); return true
        default: return false
        }
    }

    /// Typing the start of another #tag, @mention or [[link while a list is open finishes this one first:
    /// the highlighted suggestion goes in with its space, then the new one starts ("#work@" → "#work @").
    func finishBeforeNextTrigger(_ typed: String) {
        guard ["#", "@", "["].contains(typed), trigger != nil, !currentQuery.isEmpty else { return }
        if let panel, panel.isVisible, panel.chooseSelected() { return }
        // Nothing to pick: keep what's typed, just leave a space.
        dismiss()
        textView.insertText(" ", replacementRange: textView.selectedRange())
    }

    private var currentQuery: String {
        let ns = textView.string as NSString
        let caret = textView.selectedRange().location
        guard caret >= start, caret <= ns.length else { return "" }
        return ns.substring(with: NSRange(location: start, length: caret - start))
    }

    private func choose(_ item: PickerItem) {
        guard let trigger else { return }
        let ns = textView.string as NSString
        let caret = textView.selectedRange().location
        var name = item.title
        switch item.payload {
        case .entry(let url): name = Vault.displayName(url.deletingPathExtension().lastPathComponent)
        case .createPerson(let n): name = n; editor.host?.createPerson(named: n)
        case .createNote(let n): name = n; editor.host?.createNote(named: n)
        case .text: break
        }
        var insertion: String
        var range: NSRange
        switch trigger {
        case .link:
            range = NSRange(location: start, length: caret - start)
            // Swallow a "]]" that's already there.
            if caret + 2 <= ns.length, ns.substring(with: NSRange(location: caret, length: 2)) == "]]" { range.length += 2 }
            insertion = name + "]]"
        case .mention:
            range = NSRange(location: start - 1, length: caret - start + 1)
            insertion = "[[\(name)]]"
        case .tag:
            // Swallow the rest of a tag the caret is inside ("#wo|rk" → "#work").
            var end = caret
            while end < ns.length, Self.isTagChar(ns.character(at: end)) { end += 1 }
            range = NSRange(location: start - 1, length: end - start + 1)
            if case .text(let tag) = item.payload { name = tag }
            insertion = "#" + name
        }
        // Leave a space after the link so you can keep typing, unless a space or
        // punctuation already follows ("@sam." stays "[[Sam]].").
        let after = NSMaxRange(range)
        let nextIsSpace = after < ns.length && ns.character(at: after) == 32
        if after >= ns.length || !Self.isBoundary(ns.character(at: after)) { insertion += " " }
        dismiss()
        textView.replace(range, with: NSAttributedString(string: insertion, attributes: editor.styler.baseAttributes))
        // A space was already there: put the caret after it.
        if nextIsSpace {
            let caretNow = textView.selectedRange().location
            textView.setSelectedRange(NSRange(location: caretNow + 1, length: 0))
        }
    }

    func dismiss() {
        trigger = nil
        panel?.dismiss()
        panel = nil
    }
}

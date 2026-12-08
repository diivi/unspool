import UnspoolCore
import UIKit

/// `[[` suggests notes, `@` people, `#` tags. Suggestions replace the keyboard bar's tools while
/// you type; tap one to finish it.
struct Completion: Equatable {
    enum Kind { case link, person, tag }
    let kind: Kind
    /// From the trigger through the caret.
    let range: NSRange
    let query: String
}

struct Suggestion {
    let title: String
    var subtitle: String?
    var isNew = false
    let accept: () -> Void
}

extension EditorController {
    func updateCompletion() {
        let found = detectCompletion()
        guard found != completion else { return }
        completion = found
        if let found { bar.showSuggestions(suggestions(for: found)) } else { bar.showTools() }
    }

    private func detectCompletion() -> Completion? {
        let sel = textView.selectedRange
        guard sel.length == 0, textView.markedTextRange == nil else { return nil }
        let ns = storage.string as NSString
        let line = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let before = ns.substring(with: NSRange(location: line.location, length: sel.location - line.location))
        let b = before as NSString

        // [[ with no ]] after it.
        let open = b.range(of: "[[", options: .backwards)
        if open.location != NSNotFound {
            let query = b.substring(from: NSMaxRange(open))
            if !query.contains("]]"), !query.contains("|"), (query as NSString).length <= 60 {
                return Completion(kind: .link, range: NSRange(location: line.location + open.location, length: sel.location - line.location - open.location), query: query)
            }
        }
        // @name or #tag right before the caret.
        var i = b.length
        var spaces = 0
        while i > 0 {
            let c = b.character(at: i - 1)
            guard let scalar = Unicode.Scalar(c) else { break }
            if c == 64 || c == 35 { break }  // @ #
            if c == 32 { spaces += 1; if spaces > 2 { return nil } } else if !CharacterSet.alphanumerics.contains(scalar), !"_-/'.".unicodeScalars.contains(scalar) { return nil }
            i -= 1
        }
        guard i > 0 else { return nil }
        let trigger = b.character(at: i - 1)
        // Only at a word start: not "me@x.com" or "C#".
        if i >= 2, let prev = Unicode.Scalar(b.character(at: i - 2)), !CharacterSet.whitespaces.contains(prev), !"([{\"'".unicodeScalars.contains(prev) { return nil }
        let query = b.substring(from: i)
        let range = NSRange(location: line.location + i - 1, length: b.length - i + 1)
        if trigger == 35 {
            // Tags have no spaces; "# " is a heading.
            guard !query.contains(" ") else { return nil }
            return Completion(kind: .tag, range: range, query: query)
        }
        guard query.count <= 30, !query.hasSuffix("  ") else { return nil }
        return Completion(kind: .person, range: range, query: query)
    }

    private func suggestions(for c: Completion) -> [Suggestion] {
        let q = TextSearch.fold(c.query.trimmingCharacters(in: .whitespaces))
        func rank(_ name: String) -> Int? {
            let n = TextSearch.fold(name)
            if q.isEmpty { return 1 }
            if n.hasPrefix(q) { return 0 }
            return n.contains(q) ? 1 : nil
        }
        switch c.kind {
        case .link, .person:
            let people = c.kind == .person
            let pool = store.entries.filter { (!people || $0.kind == .person) && $0.url != model.url }
            var ranked: [(EntryMeta, Int)] = []
            for e in pool { if let r = rank(e.name) { ranked.append((e, r)) } }
            ranked.sort { a, b in a.1 != b.1 ? a.1 < b.1 : a.0.updated > b.0.updated }
            var out: [Suggestion] = []
            for (e, _) in ranked.prefix(12) {
                let name = e.name
                let sub: String? = e.kind == .person && !people ? "person" : nil
                out.append(Suggestion(title: name, subtitle: sub) { [weak self] in self?.finish(c, with: name) })
            }
            let typed = c.query.trimmingCharacters(in: .whitespaces)
            if !typed.isEmpty, !pool.contains(where: { TextSearch.fold($0.name) == q }) {
                out.append(Suggestion(title: people ? "Add \(typed)" : "New “\(typed)”", isNew: true) { [weak self] in
                    guard let self else { return }
                    if people { _ = self.store.person(named: typed) }
                    self.finish(c, with: Vault.sanitize(typed))
                })
            }
            return out
        case .tag:
            let tags = store.vault?.tagCounts() ?? []
            var ranked: [(TagCount, Int)] = []
            for t in tags { if let r = rank(t.name) { ranked.append((t, r)) } }
            ranked.sort { a, b in a.1 != b.1 ? a.1 < b.1 : a.0.count > b.0.count }
            var out: [Suggestion] = []
            for (t, _) in ranked.prefix(12) {
                let name = t.name
                out.append(Suggestion(title: "#" + name, subtitle: "\(t.count)") { [weak self] in self?.finish(c, with: name) })
            }
            return out
        }
    }

    private func finish(_ c: Completion, with name: String) {
        var range = c.range
        let ns = storage.string as NSString
        let text: String
        switch c.kind {
        case .link, .person:
            // A "]]" already after the caret is replaced too.
            if NSMaxRange(range) + 2 <= ns.length, ns.substring(with: NSRange(location: NSMaxRange(range), length: 2)) == "]]" { range.length += 2 }
            text = "[[\(name)]]"
        case .tag:
            text = "#\(name) "
        }
        replace(range, with: NSAttributedString(string: text, attributes: styler.baseAttributes))
        completion = nil
        bar.showTools()
    }

    /// The bar's # @ [[ buttons type the trigger, which opens suggestions.
    func typeTrigger(_ trigger: String) {
        let ns = storage.string as NSString
        let at = textView.selectedRange.location
        let needsSpace = at > 0 && !(CharacterSet.whitespacesAndNewlines.contains(Unicode.Scalar(ns.character(at: at - 1)) ?? " "))
        textView.insertText((needsSpace ? " " : "") + trigger)
    }
}

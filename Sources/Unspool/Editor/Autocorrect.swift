import AppKit
import UnspoolCore

/// Fixes the word you just finished (on space, Return or punctuation), and only toward a common
/// English word: "teh" → "the", "becuase" → "because". Names, words you capitalize mid-sentence,
/// your notes' and people's names, #tags, links and code are left alone.
/// Backspace right after a fix puts back what you typed, and that word is never fixed again.
///
/// macOS's own autocorrect would load language-detection and prediction models into the app
/// (tens of MB). This asks the system spell checker (a separate process) about one word at a
/// time, and only after the word missed the built-in list of ~83,000 common words.
@MainActor
final class Autocorrect {
    private unowned let editor: EditorViewController
    private lazy var common: WordList? = Bundle.main.url(forResource: "common-words", withExtension: "txt").flatMap(WordList.init)
    private lazy var spellTag = NSSpellChecker.uniqueSpellDocumentTag()
    /// The last fix: the corrected word's range, what was typed, and where the caret was after it.
    private var last: (range: NSRange, original: String, caret: Int)?
    /// Words you took back with Backspace, kept across launches.
    private var neverFix = Set(UserDefaults.standard.stringArray(forKey: "autocorrectKeep") ?? [])
    private var applying = false
    private var underlineTimer: Timer?
    private var underlined: NSRange?

    init(editor: EditorViewController) {
        self.editor = editor
    }

    private var textView: EditorTextView { editor.textView }

    /// Any other change ends the chance to take the last fix back.
    func textDidChange() {
        if !applying { last = nil }
    }

    /// After a typed key's insertion has finished. Only a word-ending character triggers a check.
    func didType() {
        guard !applying, Settings.autocorrect, let event = NSApp.currentEvent, event.type == .keyDown,
              !textView.hasMarkedText(), !editor.autocomplete.isActive else { return }
        let ns = textView.string as NSString
        let caret = textView.selectedRange().location
        guard textView.selectedRange().length == 0, caret >= 2, caret <= ns.length else { return }
        let boundary = ns.character(at: caret - 1)
        guard Self.isBoundary(boundary), event.characters?.utf16.last == boundary || boundary == 10 else { return }
        guard let range = wordRange(before: caret - 1, in: ns) else { return }
        fix(range, caret: caret, in: ns)
    }

    /// Backspace right after a fix: undo it, keep what was typed.
    func handle(_ selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.deleteBackward(_:)), let last,
              textView.selectedRange() == NSRange(location: last.caret, length: 0) else { return false }
        self.last = nil
        neverFix.insert(last.original.lowercased())
        UserDefaults.standard.set(neverFix.sorted(), forKey: "autocorrectKeep")
        NSSpellChecker.shared.ignoreWord(last.original, inSpellDocumentWithTag: spellTag)
        let span = NSRange(location: last.range.location, length: last.caret - last.range.location)
        clearUnderline()
        applying = true
        editor.quietly { textView.replaceWhileTyping(span, with: last.original) }
        applying = false
        return true
    }

    // MARK: Deciding

    /// The word that ends at `end`: letters and inner apostrophes, nothing glued to it
    /// that makes it a tag, mention, link, path, handle or number.
    private func wordRange(before end: Int, in ns: NSString) -> NSRange? {
        var start = end
        while start > 0, Self.isWordChar(ns.character(at: start - 1)) { start -= 1 }
        while start < end, ns.character(at: start) == 39 { start += 1 }  // leading '
        var stop = end
        while stop > start, ns.character(at: stop - 1) == 39 { stop -= 1 }  // trailing '
        // One letter: only "i", which becomes "I".
        guard stop - start >= 2 || (stop - start == 1 && ns.character(at: start) == 105) else { return nil }
        if start > 0, let scalar = Unicode.Scalar(ns.character(at: start - 1)),
           "#@[/\\_-`~|<>=+&%$.0123456789".unicodeScalars.contains(scalar) || CharacterSet.letters.contains(scalar) { return nil }
        return NSRange(location: start, length: stop - start)
    }

    private func fix(_ range: NSRange, caret: Int, in ns: NSString) {
        let word = ns.substring(with: range)
        let lower = word.lowercased()
        guard let common, !neverFix.contains(lower) else { return }
        // "i", "i'm", "i've": the pronoun is always capitalized.
        if word == "i" || word.hasPrefix("i'") && common.contains(lower) {
            apply("I" + word.dropFirst(), to: range, typed: word, caret: caret)
            return
        }
        if Self.alwaysContract.contains(lower), let contraction = Self.contraction(lower, in: common) {
            apply(word.first!.isUppercase ? contraction.prefix(1).uppercased() + contraction.dropFirst() : contraction,
                  to: range, typed: word, caret: caret)
            return
        }
        guard !common.contains(lower) else { return }
        guard word.unicodeScalars.allSatisfy({ $0.isASCII }) else { return }  // English only
        // Capitalized mid-sentence: a name. ALL CAPS or iPhone-style: on purpose.
        let first = word.first!
        let rest = word.dropFirst()
        if rest.contains(where: \.isUppercase) { return }
        if first.isUppercase, !isSentenceStart(range.location, in: ns) { return }
        // Inside a link, tag, web address, code or markdown syntax.
        if let storage = textView.textStorage {
            for key in [NSAttributedString.Key.unspoolLink, .unspoolURL, .unspoolTag, .backgroundColor, .unspoolMarkup]
            where storage.attribute(key, at: range.location, effectiveRange: nil) != nil { return }
        }
        if editor.vault.entry(named: word) != nil { return }
        let checker = NSSpellChecker.shared
        if checker.hasLearnedWord(word) { return }
        // Only the apostrophe missing ("thats", "dont", "shes"): macOS accepts some of these as words.
        if let contraction = Self.contraction(lower, in: common) {
            apply(first.isUppercase ? contraction.prefix(1).uppercased() + contraction.dropFirst() : contraction,
                  to: range, typed: word, caret: caret)
            return
        }
        let miss = checker.checkSpelling(of: word, startingAt: 0, language: "en", wrap: false,
                                         inSpellDocumentWithTag: spellTag, wordCount: nil)
        guard miss.location != NSNotFound else { return }  // a real word, just not a common one

        let whole = NSRange(location: 0, length: (word as NSString).length)
        // Two words with the space missed ("alot", "deletinga") beat dropping a letter.
        var candidate = split(word, in: common) ?? checker.correction(forWordRange: whole, in: word, language: "en", inSpellDocumentWithTag: spellTag)
        if let c = candidate, !isSafe(c, for: word, in: common) {
            // The system's fix lacks only an apostrophe ("tahts" → "thats"): use the common
            // word it means ("that's"). Anything else uncommon ("iphone" → "iPhone"): leave the word alone.
            if let contraction = Self.contraction(c.lowercased(), in: common), Typo.distance(contraction, word) <= 2 {
                candidate = contraction
            } else {
                return
            }
        } else if candidate == nil {
            // No confident fix: take the system's top guess when it's one slip ("goign"),
            // or only a missing apostrophe ("im" → "I'm").
            candidate = checker.guesses(forWordRange: whole, in: word, language: "en", inSpellDocumentWithTag: spellTag)?
                .prefix(3).first { g in
                    guard !g.contains(" "), isSafe(g, for: word, in: common) else { return false }
                    return g.replacingOccurrences(of: "'", with: "").lowercased() == lower || word.count >= 3 && Typo.distance(g, word) == 1
                }
        }
        guard var replacement = candidate, replacement.lowercased() != lower else { return }
        if first.isUppercase, let f = replacement.first, f.isLowercase { replacement = f.uppercased() + replacement.dropFirst() }
        apply(replacement, to: range, typed: word, caret: caret)
    }

    private func apply(_ replacement: String, to range: NSRange, typed word: String, caret: Int) {
        applying = true
        let delta = (replacement as NSString).length - range.length
        editor.quietly {
            textView.replaceWhileTyping(range, with: replacement)
            textView.setSelectedRange(NSRange(location: caret + delta, length: 0))
        }
        applying = false
        let fixed = NSRange(location: range.location, length: (replacement as NSString).length)
        last = (fixed, word, caret + delta)
        underline(fixed)
    }

    /// Only ever a common word, close to what was typed. Two words only when the space
    /// was all that was missing ("deletinga" → "deleting a").
    private func isSafe(_ candidate: String, for word: String, in common: WordList) -> Bool {
        let parts = candidate.lowercased().split(separator: " ").map(String.init)
        guard !parts.isEmpty, parts.allSatisfy(common.contains) else { return false }
        if parts.count > 1 { return parts.joined() == word.lowercased() }
        return Typo.distance(candidate, word) <= 2
    }

    /// "deletinga" → "deleting a", "infact" → "in fact": both halves common, each at least two
    /// letters (or "a"). The longer first half wins.
    private func split(_ word: String, in common: WordList) -> String? {
        let chars = Array(word)
        guard chars.count >= 4, !word.contains("'") else { return nil }
        func ok(_ part: String) -> Bool { (part.count >= 2 || part.lowercased() == "a") && common.contains(part.lowercased()) }
        for cut in stride(from: chars.count - 1, through: 1, by: -1) {
            let head = String(chars[..<cut]), tail = String(chars[cut...])
            if ok(head), ok(tail) { return head + " " + tail }
        }
        return nil
    }

    /// "thats" → "that's", "dont" → "don't", "youre" → "you're": the word with an apostrophe put
    /// back before a contraction ending, when that's a common word and the word itself isn't.
    private static let isHeads: Set<String> = ["that", "what", "who", "it", "he", "she", "there", "here", "where",
                                               "how", "when", "why", "let", "everyone", "everything", "nothing", "something", "someone"]

    /// On the common-word list without the apostrophe, but nearly always meant with it.
    /// (Never "its", "lets", "were", "well", "ill", "shell", "wed": those are words.)
    private static let alwaysContract: Set<String> = ["shes", "hes", "whats", "cant", "wont"]

    static func contraction(_ lower: String, in common: WordList) -> String? {
        guard !common.contains(lower) || alwaysContract.contains(lower), !lower.contains("'") else { return nil }
        for ending in ["nt", "s", "re", "ve", "ll", "d", "m"] where lower.hasSuffix(ending) && lower.count > ending.count + 1 {
            let head = lower.dropLast(ending.count)
            // "'s" only after these, so plurals ("cafes") never turn into "cafe's".
            if ending == "s", !Self.isHeads.contains(String(head)) { continue }
            let fixed = ending == "nt" ? head + "n't" : head + "'" + ending
            if common.contains(String(fixed)) { return String(fixed) }
        }
        return nil
    }

    private func isSentenceStart(_ location: Int, in ns: NSString) -> Bool {
        var i = location - 1
        while i >= 0 {
            let c = ns.character(at: i)
            if c == 10 { return true }
            if c == 32 || c == 9 || c == 34 || c == 40 || c == 42 || c == 95 || c == 62 || c == 45 { i -= 1; continue }  // space " ( * _ > -
            return c == 46 || c == 33 || c == 63  // . ! ?
        }
        return true
    }

    // MARK: Feedback

    /// A dotted underline under the fixed word for a moment, so a fix never goes unnoticed.
    private func underline(_ range: NSRange) {
        clearUnderline()
        guard let lm = textView.layoutManager else { return }
        lm.addTemporaryAttributes([
            .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
            .underlineColor: Theme.link.withAlphaComponent(0.7),
        ], forCharacterRange: range)
        underlined = range
        underlineTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.clearUnderline() }
        }
    }

    private func clearUnderline() {
        underlineTimer?.invalidate()
        underlineTimer = nil
        // Only the word: clearing the whole note would make macOS redraw (and re-measure) all of it.
        guard let range = underlined, let lm = textView.layoutManager, let storage = textView.textStorage else { return }
        underlined = nil
        // Its paragraph, in case text was typed before the word since.
        let ns = storage.string as NSString
        guard range.location < ns.length else { return }
        let paragraph = ns.paragraphRange(for: NSRange(location: range.location, length: 0))
        lm.removeTemporaryAttribute(.underlineStyle, forCharacterRange: paragraph)
        lm.removeTemporaryAttribute(.underlineColor, forCharacterRange: paragraph)
    }

    // MARK: Characters

    private static func isWordChar(_ c: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(c) else { return false }
        return CharacterSet.letters.contains(scalar) || c == 39  // '
    }

    /// Space, Return, or punctuation that ends a word.
    private static func isBoundary(_ c: unichar) -> Bool {
        c == 32 || c == 10 || c == 9 || ".,;:!?)\"".utf16.contains(c)
    }
}

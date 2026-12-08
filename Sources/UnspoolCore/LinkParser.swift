import Foundation

/// A `[[Target]]`, `[[Target|alias]]`, `[[Target#Heading]]` or embed `![[file.png|300]]`.
public struct WikiLink: Equatable, Sendable {
    /// Whole match, including `!` for embeds and both bracket pairs. UTF-16 (NSString) units.
    public var range: NSRange
    /// Just the target name inside the brackets.
    public var targetRange: NSRange
    public var target: String
    /// Text after `#` (heading), without the `#`.
    public var heading: String?
    /// Text after `|`. For embeds this is the display width, e.g. "300".
    public var alias: String?
    public var isEmbed: Bool

    /// Case- and whitespace-insensitive key used to match links to entry names.
    public var key: String { LinkParser.key(target) }
}

public enum LinkParser {
    // ![[target#heading|alias]]  — no brackets or newlines inside.
    nonisolated(unsafe) private static let regex = try! NSRegularExpression(
        pattern: #"(!?)\[\[([^\[\]\n|#]+)(?:#([^\[\]\n|]*))?(?:\|([^\[\]\n]*))?\]\]"#
    )

    public static func key(_ name: String) -> String {
        Vault.displayName(name.trimmingCharacters(in: .whitespaces)).lowercased()
    }

    public static func links(in text: String) -> [WikiLink] {
        let ns = text as NSString
        return links(in: ns, range: NSRange(location: 0, length: ns.length))
    }

    public static func links(in ns: NSString, range: NSRange) -> [WikiLink] {
        var result: [WikiLink] = []
        regex.enumerateMatches(in: ns as String, range: range) { m, _, _ in
            guard let m else { return }
            let targetRange = m.range(at: 2)
            let target = ns.substring(with: targetRange).trimmingCharacters(in: .whitespaces)
            guard !target.isEmpty else { return }
            let heading = m.range(at: 3).location != NSNotFound ? ns.substring(with: m.range(at: 3)) : nil
            let alias = m.range(at: 4).location != NSNotFound ? ns.substring(with: m.range(at: 4)) : nil
            result.append(WikiLink(range: m.range, targetRange: targetRange, target: target,
                                   heading: heading, alias: alias, isEmbed: m.range(at: 1).length == 1))
        }
        return result
    }

    /// Rewrites every link (and embed) pointing at `old` so it points at `new`,
    /// keeping headings and aliases. Returns the new text and how many links changed.
    public static func rewrite(_ text: String, from old: String, to new: String) -> (String, Int) {
        let oldKey = key(old)
        let ns = text as NSString
        let targets = links(in: text).filter { $0.key == oldKey }.map(\.targetRange)
        guard !targets.isEmpty else { return (text, 0) }
        let out = NSMutableString(string: ns)
        for r in targets.reversed() { out.replaceCharacters(in: r, with: new) }
        return (out as String, targets.count)
    }
}

public enum TextStats {
    /// Words = runs of non-whitespace. Attachment characters (U+FFFC) and embeds
    /// are not words.
    public static func wordCount(_ text: String) -> Int {
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            let isSpace = scalar.properties.isWhitespace || scalar == "\u{FFFC}"
            if isSpace { inWord = false } else if !inWord { inWord = true; count += 1 }
        }
        return count
    }

    /// Word count of a markdown body, ignoring `![[embeds]]` and bare markup like `#` or `-`.
    public static func bodyWordCount(_ body: String) -> Int {
        var text = body
        if text.contains("![[") {
            let ns = NSMutableString(string: text)
            for l in LinkParser.links(in: text).reversed() where l.isEmbed {
                ns.replaceCharacters(in: l.range, with: " ")
            }
            text = ns as String
        }
        var count = 0
        for token in text.split(whereSeparator: { $0.isWhitespace || $0 == "\u{FFFC}" }) {
            if token.contains(where: { $0.isLetter || $0.isNumber }) { count += 1 }
        }
        return count
    }

    /// First meaningful line, markdown stripped, at most `limit` characters.
    /// `skipping`: a line equal to this (usually the entry's own name as a heading) is passed over.
    public static func preview(_ body: String, limit: Int = 100, skipping title: String? = nil) -> String {
        for raw in body.split(separator: "\n", omittingEmptySubsequences: true) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            // Heading, quote and list marks, but not a tag's "#" ("#weight 72 kg" stays as it is).
            line = line.replacingOccurrences(of: #"^(?:[ \t]*(?:#{1,6}(?=[ \t]|$)|[>*+-](?=[ \t]|$)|[ \t]))+"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"(?<!!)\[([^\[\]\n]+)\]\([^()\s]+\)"#, with: "$1", options: .regularExpression)
            line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "*", with: "")
                .replacingOccurrences(of: "__", with: "").replacingOccurrences(of: "`", with: "")
                .replacingOccurrences(of: "[[", with: "")
                .replacingOccurrences(of: "]]", with: "")
                .trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("!") || line.isEmpty { continue }
            if let title, line.caseInsensitiveCompare(title) == .orderedSame { continue }
            return line.count > limit ? String(line.prefix(limit)) + "…" : line
        }
        return ""
    }
}

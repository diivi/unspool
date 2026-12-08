import Foundation

/// A `#topic` in the text. `#work/drift` nests under `#work`.
public struct TagMatch: Equatable, Sendable {
    /// From the `#` to the end of the name. UTF-16 (NSString) units.
    public var range: NSRange
    /// As typed, without the `#`.
    public var name: String
    public var key: String { TagParser.key(name) }
}

public enum TagParser {
    /// `#` at the start or after a space or opening punctuation, then letters, digits, `_ - /`.
    /// Not: headings (`# Title`), `C#`, `[[Note#Heading]]`, `x.com/#top`, `#1`.
    nonisolated(unsafe) private static let regex = try! NSRegularExpression(
        pattern: #"(?<![^\s(\[{,;:"'])#([\p{L}\p{N}_][\p{L}\p{N}_\-/]*)"#)
    nonisolated(unsafe) private static let inlineCode = try! NSRegularExpression(pattern: #"`[^`\n]+`"#)

    public static func key(_ name: String) -> String { name.lowercased() }

    public static func tags(in ns: NSString, range: NSRange) -> [TagMatch] {
        var out: [TagMatch] = []
        regex.enumerateMatches(in: ns as String, range: range) { m, _, _ in
            guard let m else { return }
            var name = ns.substring(with: m.range(at: 1))
            while let last = name.last, last == "/" || last == "-" { name.removeLast() }
            guard name.contains(where: \.isLetter) else { return }
            let length = (name as NSString).length + 1
            out.append(TagMatch(range: NSRange(location: m.range.location, length: length), name: name))
        }
        return out
    }

    /// The tags of a note body, one per key (first spelling wins). Skips code.
    public static func tags(inBody body: String) -> Set<String> {
        guard body.contains("#") else { return [] }
        var seen = Set<String>()
        var out = Set<String>()
        var inFence = false
        for raw in body.split(separator: "\n", omittingEmptySubsequences: true) {
            var line = String(raw)
            if line.hasPrefix("```") { inFence.toggle(); continue }
            if inFence || !line.contains("#") { continue }
            if line.contains("`") {
                line = inlineCode.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: (line as NSString).length), withTemplate: " ")
            }
            let ns = line as NSString
            for t in tags(in: ns, range: NSRange(location: 0, length: ns.length)) where seen.insert(t.key).inserted {
                out.insert(t.name)
            }
        }
        return out
    }

    /// "work/drift" → ["work", "work/drift"].
    public static func withParents(_ key: String) -> [String] {
        var out: [String] = []
        var path = ""
        for part in key.split(separator: "/") {
            path = path.isEmpty ? String(part) : path + "/" + part
            out.append(path)
        }
        return out
    }
}

public struct TagCount: Equatable, Sendable {
    public let key: String
    /// Display name: the most recent spelling, full path ("work/drift").
    public let name: String
    /// Notes with this tag or one nested under it.
    public let count: Int
    public var depth: Int { key.filter { $0 == "/" }.count }
    /// The last path component, shown indented under its parent.
    public var leaf: String { name.split(separator: "/").last.map(String.init) ?? name }
}

public struct RelatedNote: Sendable {
    public let meta: EntryMeta
    /// Why it's related: "#travel", "Samuel"…, strongest first.
    public let reasons: [String]
}

extension EntryMeta {
    /// Tag keys including parents: #work/drift counts as #work too.
    public var tagKeysWithParents: Set<String> {
        Set(tags.flatMap { TagParser.withParents(TagParser.key($0)) })
    }
}

extension Vault {
    /// Every tag with how many notes use it. Parents first, children right under them.
    public func tagCounts() -> [TagCount] {
        var counts: [String: Int] = [:]
        var names: [String: (String, Date)] = [:]
        for e in entries {
            for key in e.tagKeysWithParents { counts[key, default: 0] += 1 }
            for name in e.tags {
                // Spell each path segment the way it was last typed.
                let parts = name.split(separator: "/").map(String.init)
                for i in parts.indices {
                    let path = parts[...i].joined(separator: "/")
                    let key = TagParser.key(path)
                    if let (_, when) = names[key], when > e.updated { continue }
                    names[key] = (path, e.updated)
                }
            }
        }
        func sorted(_ keys: [String]) -> [String] {
            keys.sorted { a, b in
                let ca = counts[a] ?? 0, cb = counts[b] ?? 0
                return ca != cb ? ca > cb : a < b
            }
        }
        var children: [String: [String]] = [:]
        var roots: [String] = []
        for key in counts.keys {
            if let slash = key.lastIndex(of: "/") { children[String(key[..<slash]), default: []].append(key) } else { roots.append(key) }
        }
        var out: [TagCount] = []
        func add(_ key: String) {
            out.append(TagCount(key: key, name: names[key]?.0 ?? key, count: counts[key] ?? 0))
            for child in sorted(children[key] ?? []) { add(child) }
        }
        for root in sorted(roots) { add(root) }
        return out
    }

    /// Notes tagged `key` or something nested under it.
    public func entries(tagged key: String) -> [EntryMeta] {
        let key = TagParser.key(key)
        return entries.filter { $0.tagKeysWithParents.contains(key) }
    }

    /// Notes that share the most tags, [[links]] and people with `meta`. Notes that link to it,
    /// or that it links to, are left out: those already show in "Linked from" or in the text.
    public func related(to meta: EntryMeta, limit: Int = 5) -> [RelatedNote] {
        let myTags = meta.tagKeysWithParents
        let myLinks = meta.links
        guard !myTags.isEmpty || !myLinks.isEmpty else { return [] }
        var scored: [(RelatedNote, Double)] = []
        for e in entries where e.url != meta.url {
            if e.links.contains(meta.key) || myLinks.contains(e.key) { continue }
            let sharedTags = myTags.intersection(e.tagKeysWithParents)
            let sharedLinks = myLinks.intersection(e.links)
            guard !sharedTags.isEmpty || !sharedLinks.isEmpty else { continue }
            // A shared #work/drift also shares #work, so exact matches weigh more by themselves.
            let score = Double(sharedTags.count) * 2 + Double(sharedLinks.count)
            // Name the most specific shared tags only: "#work/drift", not also "#work".
            let leafTags = sharedTags.filter { t in !sharedTags.contains { $0.hasPrefix(t + "/") } }
            let tagNames = leafTags.sorted().map { key in
                "#" + (e.tags.first { TagParser.key($0) == key } ?? meta.tags.first { TagParser.key($0) == key } ?? key)
            }
            let linkNames = sharedLinks.sorted().map { key in entry(named: key)?.name ?? key }
            scored.append((RelatedNote(meta: e, reasons: tagNames + linkNames), score))
        }
        scored.sort { a, b in a.1 != b.1 ? a.1 > b.1 : a.0.meta.updated > b.0.meta.updated }
        return scored.prefix(limit).map(\.0)
    }
}

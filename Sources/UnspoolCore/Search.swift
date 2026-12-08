import Foundation

/// Full-text search straight from disk, nothing kept in memory. Every word of the query must
/// appear somewhere in the note (any order), ignoring case and accents. Plain-ASCII words are
/// matched on the raw bytes without decoding the file: about 7 ms for 500 notes.
public enum TextSearch {
    /// Lowercased, accent-free words of a query.
    public static func words(_ query: String) -> [String] {
        fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    public static func fileMatches(_ url: URL, words: [String]) -> Bool {
        guard !words.isEmpty, let data = try? Data(contentsOf: url) else { return false }
        return matches(data, words: words)
    }

    public static func matches(_ data: Data, words: [String]) -> Bool {
        let needles = words.map { Array($0.utf8) }
        let allASCII = needles.allSatisfy { $0.allSatisfy { $0 < 128 } }
        var accented = false
        let fast: Bool = data.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            let start = bodyStart(b)
            // Lead bytes of Latin accented letters (U+00C0–U+017F): "café" needs folding to match "cafe".
            accented = b[start...].contains { $0 >= 0xC3 && $0 <= 0xC5 }
            return allASCII && needles.allSatisfy { contains(b, from: start, $0) }
        }
        if fast { return true }
        guard !allASCII || accented, let text = String(data: data, encoding: .utf8) else { return false }
        let body = fold(FrontmatterCodec.split(text).1)
        return words.allSatisfy { body.contains($0) }
    }

    /// The line holding the first query word, trimmed around it, for showing under a result.
    public static func snippet(in url: URL, words: [String], limit: Int = 120) -> String {
        guard let first = words.first, let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        let body = FrontmatterCodec.split(text).1
        guard let r = body.range(of: first, options: [.caseInsensitive, .diacriticInsensitive]) else { return "" }
        let lineStart = body[..<r.lowerBound].lastIndex(of: "\n").map { body.index(after: $0) } ?? body.startIndex
        let lineEnd = body[r.upperBound...].firstIndex(of: "\n") ?? body.endIndex
        var line = plain(String(body[lineStart..<lineEnd])).trimmingCharacters(in: .whitespaces)
        // A long line starts a little before the match, so the match is always in view.
        if line.count > limit, let m = line.range(of: first, options: [.caseInsensitive, .diacriticInsensitive]) {
            let offset = line.distance(from: line.startIndex, to: m.lowerBound)
            if offset > 40 { line = "…" + String(line.dropFirst(offset - 40)) }
        }
        if line.count > limit { line = String(line.prefix(limit)) + "…" }
        return line
    }

    /// A markdown line as it reads: `[[Note|label]]` → label, `[[Note]]` → Note, `[text](url)` → text,
    /// no heading, checkbox or emphasis marks.
    public static func plain(_ line: String) -> String {
        var s = line
        for (pattern, template) in [
            (#"!?\[\[[^\]|\n]+\|([^\]\n]+)\]\]"#, "$1"),
            (#"!?\[\[([^\]\n]+)\]\]"#, "$1"),
            (#"!?\[([^\]\n]*)\]\([^)\s]*\)"#, "$1"),
            (#"^\s*#{1,6}\s+"#, ""),
            (#"^\s*[-*]\s+\[[ xX]\]\s+"#, ""),
            (#"^\s*>\s?"#, ""),
            (#"\*\*|__|~~|`"#, ""),
        ] {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return s
    }

    /// Index just past the frontmatter, if there is one.
    private static func bodyStart(_ b: UnsafeBufferPointer<UInt8>) -> Int {
        guard b.count > 4, b[0] == 45, b[1] == 45, b[2] == 45, b[3] == 10 else { return 0 }
        var i = 4
        while i + 3 < b.count {
            if b[i] == 10, b[i + 1] == 45, b[i + 2] == 45, b[i + 3] == 45 {
                var j = i + 4
                while j < b.count, b[j] != 10 { j += 1 }
                return min(b.count, j + 1)
            }
            i += 1
        }
        return 0
    }

    /// Case-insensitive (ASCII) substring search.
    private static func contains(_ b: UnsafeBufferPointer<UInt8>, from start: Int, _ needle: [UInt8]) -> Bool {
        let m = needle.count
        guard m > 0, b.count - start >= m else { return m == 0 }
        let first = needle[0]
        var i = start
        let last = b.count - m
        while i <= last {
            var c = b[i]
            if c >= 65 && c <= 90 { c += 32 }
            if c == first {
                var j = 1
                while j < m {
                    var x = b[i + j]
                    if x >= 65 && x <= 90 { x += 32 }
                    if x != needle[j] { break }
                    j += 1
                }
                if j == m { return true }
            }
            i += 1
        }
        return false
    }
}

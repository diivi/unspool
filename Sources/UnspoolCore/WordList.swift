import Foundation

/// A sorted, newline-separated word file searched in place: no parsing, no per-word objects.
/// The file is memory-mapped, so only the few pages a lookup touches are ever read in.
public final class WordList: @unchecked Sendable {
    private let data: Data

    public init?(contentsOf url: URL) {
        guard let d = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        data = d
    }

    public init(sortedLines: Data) { data = sortedLines }

    /// Exact, byte-wise match. The file must be sorted with `LC_ALL=C sort`.
    public func contains(_ word: String) -> Bool {
        let target = Array(word.utf8)
        guard !target.isEmpty else { return false }
        return data.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            var lo = 0, hi = b.count
            while lo < hi {
                var s = (lo + hi) / 2
                while s > lo, b[s - 1] != 10 { s -= 1 }
                var e = s
                while e < hi, b[e] != 10 { e += 1 }
                switch Self.compare(b, s, e, target) {
                case 0: return true
                case ..<0: lo = e + 1
                default: hi = s
                }
            }
            return false
        }
    }

    private static func compare(_ b: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int, _ t: [UInt8]) -> Int {
        let n = min(e - s, t.count)
        for i in 0..<n where b[s + i] != t[i] { return Int(b[s + i]) - Int(t[i]) }
        return (e - s) - t.count
    }
}

public enum Typo {
    /// Edits between two words, a swap of neighbours counting as one ("becuase" → "because": 1).
    public static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a.lowercased()), b = Array(b.lowercased())
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
            }
        }
        return d[a.count][b.count]
    }
}

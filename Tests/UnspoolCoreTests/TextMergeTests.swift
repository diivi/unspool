import Testing
@testable import UnspoolCore

@Suite struct TextMergeTests {
    private func merge(_ b: String, _ m: String, _ t: String) -> String { TextMerge.merge(base: b, mine: m, theirs: t) }

    @Test func oneSideChanged() {
        #expect(merge("a\nb", "a\nb\nc", "a\nb") == "a\nb\nc")
        #expect(merge("a\nb", "a\nb", "x\nb") == "x\nb")
        #expect(merge("a", "b", "b") == "b")
    }

    @Test func differentPlaces() {
        #expect(merge("one\ntwo\nthree", "ONE\ntwo\nthree", "one\ntwo\nthree\nfour") == "ONE\ntwo\nthree\nfour")
        #expect(merge("one\ntwo\nthree", "one\nthree", "zero\none\ntwo\nthree") == "zero\none\nthree")
    }

    @Test func samePlaceKeepsBoth() {
        #expect(merge("base", "base mac", "base\n\nphone\n") == "base mac\n\nphone\n")
        #expect(merge("base", "base mac", "base phone") == "base mac\nbase phone")
        #expect(merge("a\n", "a\nmac\n", "a\nphone\n") == "a\nmac\nphone\n")
        #expect(merge("", "mac", "phone") == "mac\nphone")
    }

    /// Whatever either side added is always in the result.
    @Test func nothingWrittenIsLost() {
        var seed: UInt64 = 7
        func roll(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        for round in 0..<500 {
            let base = (0..<roll(8)).map { _ in ["", "x", "y", "z"][roll(4)] }
            func edit(_ who: String) -> [String] {
                var l = base
                for k in 0...roll(4) {
                    if !l.isEmpty, roll(3) == 0 { l.remove(at: roll(l.count)) }
                    l.insert("\(who)\(round)-\(k)", at: roll(l.count + 1))
                }
                return l
            }
            let m = edit("m"), t = edit("t")
            let out = Set(merge(base.joined(separator: "\n"), m.joined(separator: "\n"), t.joined(separator: "\n")).components(separatedBy: "\n"))
            for line in m + t where line.hasPrefix("m") || line.hasPrefix("t") { #expect(out.contains(line)) }
        }
    }

    @Test func reconcileKeepsHeaderFromDisk() {
        let disk = Frontmatter(otherLines: ["pinned: true"])
        let r = Vault.reconcile(body: "a b", front: Frontmatter(), base: "a", onDisk: (disk, "a"))
        #expect(r.body == "a b" && r.front?.isPinned == true)
        #expect(Vault.reconcile(body: "a", front: nil, base: "a", onDisk: nil).body == "a")
    }

    @Test func caretStaysWithItsText() {
        #expect(TextMerge.caret(2, from: "abcd", to: "abcdXX") == 2)
        #expect(TextMerge.caret(4, from: "abcd", to: "XXabcd") == 6)
        #expect(TextMerge.caret(3, from: "abc", to: "a") == 1)
    }
}

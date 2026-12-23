import Foundation

/// Puts together two edits of the same note (this device's and another's), given the text both
/// started from. Works by lines. Where both changed the same place, both versions are kept, this
/// device's first: a line too many is better than a line lost.
public enum TextMerge {
    public static func merge(base: String, mine: String, theirs: String) -> String {
        if theirs == base || mine == theirs { return mine }
        if mine == base { return theirs }
        let b = base.components(separatedBy: "\n")
        let m = mine.components(separatedBy: "\n")
        let t = theirs.components(separatedBy: "\n")
        let inMine = matches(b, m), inTheirs = matches(b, t)

        var out: [String] = []
        var bi = 0, mi = 0, ti = 0
        for i in 0...b.count {
            // Lines all three have are the anchors; what lies between two of them is settled together.
            let mAt = i == b.count ? m.count : inMine[i]
            let tAt = i == b.count ? t.count : inTheirs[i]
            guard let mAt, let tAt else { continue }
            out += settle(base: Array(b[bi..<i]), mine: Array(m[mi..<mAt]), theirs: Array(t[ti..<tAt]))
            if i < b.count { out.append(b[i]) }
            bi = i + 1; mi = mAt + 1; ti = tAt + 1
        }
        return out.joined(separator: "\n")
    }

    private static func settle(base: [String], mine: [String], theirs: [String]) -> [String] {
        if theirs == base || mine == theirs { return mine }
        if mine == base { return theirs }
        // Both changed it. Theirs follows mine, without the lines that were already there.
        let known = Set(base + mine).subtracting([""])
        let added = theirs.filter { !known.contains($0) }
        return added.allSatisfy(\.isEmpty) ? mine : mine + added
    }

    /// For each line of `old`, where it is in `new` (nil: changed or gone).
    private static func matches(_ old: [String], _ new: [String]) -> [Int?] {
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var out: [Int?] = []
        var at = 0
        for i in old.indices {
            if removed.contains(i) { out.append(nil); continue }
            while inserted.contains(at) { at += 1 }
            out.append(at)
            at += 1
        }
        return out
    }

    /// Where the caret goes when `old` is replaced by `new`: it stays with the text around it.
    public static func caret(_ at: Int, from old: String, to new: String) -> Int {
        let o = Array(old.utf16), n = Array(new.utf16)
        var same = 0
        while same < min(o.count, n.count), o[same] == n[same] { same += 1 }
        if at <= same { return at }
        var tail = 0
        while tail < min(o.count, n.count) - same, o[o.count - 1 - tail] == n[n.count - 1 - tail] { tail += 1 }
        return o.count - at <= tail ? n.count - (o.count - at) : min(at, n.count)
    }
}

extension Vault {
    /// What to save for a note edited here, when its file may have changed since it was read
    /// (iCloud brought another device's edit). `base` is the text last read from or written to the file.
    /// The header's other lines (pinned, tags…) come from the file: the editor never changes them unsaved.
    public static func reconcile(body: String, front: Frontmatter?, base: String, onDisk: (Frontmatter?, String)?) -> (body: String, front: Frontmatter?) {
        guard let (diskFront, diskBody) = onDisk else { return (body, front) }
        var header = front
        if let diskFront {
            header = header ?? diskFront
            header?.otherLines = diskFront.otherLines
        }
        guard diskBody != base else { return (body, header) }
        return (TextMerge.merge(base: base, mine: trimmingTrailingSpaces(body), theirs: diskBody), header)
    }
}

import Foundation

/// The hidden YAML header at the top of every entry:
///
///     ---
///     created: 2026-12-04T09:15:22+05:30
///     updated: 2026-12-04T09:41:03+05:30
///     ---
///
/// Only `created` and `updated` are interpreted. Every other line (tags, aliases,
/// anything Obsidian or the user added) is kept verbatim and written back in order.
public struct Frontmatter: Equatable, Sendable {
    public var created: Date?
    public var updated: Date?
    public var otherLines: [String]

    public init(created: Date? = nil, updated: Date? = nil, otherLines: [String] = []) {
        self.created = created
        self.updated = updated
        self.otherLines = otherLines
    }
}

extension Frontmatter {
    /// `pinned: true`: kept at the top of the list.
    public var isPinned: Bool {
        get { otherLines.contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == "pinned: true" } }
        set {
            otherLines.removeAll { $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("pinned:") }
            if newValue { otherLines.append("pinned: true") }
        }
    }
}

public enum FrontmatterCodec {
    /// Splits file contents into its frontmatter (nil when the file has none) and the body.
    public static func split(_ text: String) -> (Frontmatter?, String) {
        guard text.hasPrefix("---") else { return (nil, text) }
        var lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) == "---" else { return (nil, text) }
        lines.removeFirst()
        guard let close = lines.firstIndex(where: {
            let t = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return t == "---" || t == "..."
        }) else { return (nil, text) }

        var fm = Frontmatter()
        for raw in lines[..<close] {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            if let value = value(of: "created", in: line) {
                fm.created = parseDate(value)
                if fm.created == nil { fm.otherLines.append(line) }
            } else if let value = value(of: "updated", in: line) {
                fm.updated = parseDate(value)
                if fm.updated == nil { fm.otherLines.append(line) }
            } else {
                fm.otherLines.append(line)
            }
        }
        let body = lines[(close + 1)...].joined(separator: "\n")
        return (fm, body)
    }

    public static func join(_ fm: Frontmatter, body: String) -> String {
        var out = "---\n"
        if let c = fm.created { out += "created: \(format(c))\n" }
        if let u = fm.updated { out += "updated: \(format(u))\n" }
        for line in fm.otherLines { out += line + "\n" }
        out += "---\n"
        return out + body
    }

    // MARK: Dates

    public static func format(_ date: Date, timeZone: TimeZone = .current) -> String {
        let style = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: timeZone)
        return date.formatted(style)
    }

    public static func parseDate(_ raw: String) -> Date? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.count >= 2, (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            s = String(s.dropFirst().dropLast())
        }
        if s.isEmpty { return nil }
        if let d = try? Date(s, strategy: .iso8601) { return d }
        if let d = try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return d }
        // Looser forms people (and Obsidian) write by hand, read in local time.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        for f in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            formatter.dateFormat = f
            if let d = formatter.date(from: s) { return d }
        }
        return nil
    }

    private static func value(of key: String, in line: String) -> String? {
        guard line.hasPrefix(key) else { return nil }
        let rest = line.dropFirst(key.count)
        guard rest.first == ":" else { return nil }
        return String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
    }
}

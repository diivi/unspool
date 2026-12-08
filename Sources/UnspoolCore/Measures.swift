import Foundation

/// A number logged with a tag: `#weight 72.4 kg`, `#bench 100kg`, `#sleep 7,5 h`.
public struct Measure: Equatable, Sendable {
    public var value: Double
    public var unit: String?

    public init(value: Double, unit: String?) {
        self.value = value
        self.unit = unit
    }

    /// "72.4 kg", "100 kg", "7.5 h".
    public var text: String { Measures.format(value) + (unit.map { " " + $0 } ?? "") }
}

/// Values after tags. The tag names the thing (one `#weight` habit for every weigh-in); the number
/// right after it is that day's value. A dot or a comma works for decimals.
public enum Measures {
    static let units = "kg|kgs|lb|lbs|g|km|mi|m|cm|mm|min|mins|h|hr|hrs|s|sec|secs|reps|steps|bpm|kcal|cal|l|ml|%"
    nonisolated(unsafe) private static let regex = try! NSRegularExpression(
        pattern: #"(?<![^\s(\[{,;:"'])#([\p{L}\p{N}_][\p{L}\p{N}_\-/]*)[ \t]+(-?\d+(?:[.,]\d+)?)(?:[ \t]?("# + units + #"))?(?![\p{L}\p{N}])"#,
        options: [.caseInsensitive])

    public static func number(_ raw: String) -> Double? {
        Double(raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    public static func format(_ v: Double) -> String {
        v.rounded() == v ? String(Int(v)) : String(format: "%.2f", v).replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
    }

    /// Where values sit in `text`: the whole "#weight 72.4 kg", the tag key, and the value.
    public static func matches(in text: String, range: NSRange? = nil) -> [(range: NSRange, key: String, measure: Measure)] {
        let ns = text as NSString
        return regex.matches(in: text, range: range ?? NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let v = number(ns.substring(with: m.range(at: 2))) else { return nil }
            let unit = m.range(at: 3).location == NSNotFound ? nil : ns.substring(with: m.range(at: 3)).lowercased()
            return (m.range, TagParser.key(ns.substring(with: m.range(at: 1))), Measure(value: v, unit: unit))
        }
    }

    /// Tag key → the last value logged in this note.
    public static func values(inBody body: String) -> [String: Measure] {
        guard body.contains("#") else { return [:] }
        var out: [String: Measure] = [:]
        for m in matches(in: body) { out[m.key] = m.measure }
        return out
    }

    /// One value per day ("yyyy-MM-dd" → value): that day's latest note wins.
    public static func series(tag: String, in entries: [EntryMeta], calendar: Calendar = .current) -> [String: Measure] {
        let key = TagParser.key(tag)
        var out: [String: (Date, Measure)] = [:]
        for e in entries where e.kind == .journal {
            guard let m = e.measures[key] else { continue }
            let day = ActivityLog.dayKey(e.created, calendar: calendar)
            if let old = out[day], old.0 > e.created { continue }
            out[day] = (e.created, m)
        }
        return out.mapValues(\.1)
    }

    /// `body` with `#tag <value>` set to `measure` (nil takes it out): every old value of the tag
    /// is removed, the new one goes at the end like a habit tick.
    public static func setting(tag: String, to measure: Measure?, in body: String) -> String {
        let key = TagParser.key(tag)
        var out = body
        for m in matches(in: body).reversed() where m.key == key {
            out = (out as NSString).replacingCharacters(in: m.range, with: "#" + tag)
        }
        out = Habit.removing(tag: tag, from: out)
        guard let measure else { return out }
        return Habit.adding(tag: "\(tag) \(measure.text)", to: out)
    }
}

/// A measured goal: `goal: 70 kg`, `goal: 120 kg`. Whether lower is better comes from the first
/// value: weight 78 with a goal of 70 is going down; a bench at 80 with a goal of 120 is going up.
public struct MeasureGoal: Equatable, Sendable {
    public var target: Double
    public var unit: String

    public init(target: Double, unit: String) {
        self.target = target
        self.unit = unit
    }

    public static func parse(_ raw: String) -> MeasureGoal? {
        let t = raw.lowercased()
        guard let r = t.range(of: #"-?\d+(?:[.,]\d+)?[ \t]?("# + Measures.units + #")(?![\p{L}])"#, options: .regularExpression) else { return nil }
        let part = String(t[r])
        guard let num = part.range(of: #"-?\d+(?:[.,]\d+)?"#, options: .regularExpression), let v = Measures.number(String(part[num])) else { return nil }
        let unit = part[num.upperBound...].trimmingCharacters(in: .whitespaces)
        return MeasureGoal(target: v, unit: unit)
    }

    /// "72.4 kg · −5.6 since 3 Sep · 2.4 to go", "best 100 kg · 20 to go", "72.4 kg".
    /// `short` leaves out "since …" (a sidebar row).
    public static func summary(_ series: [String: Measure], goal: MeasureGoal?, short: Bool = false) -> String {
        let days = series.keys.sorted()
        guard let firstKey = days.first, let lastKey = days.last, let first = series[firstKey], let last = series[lastKey] else {
            return goal.map { "Goal \(Measures.format($0.target)) \($0.unit) · click a day to log" } ?? "Click a day to log a value"
        }
        let unit = last.unit ?? goal?.unit ?? ""
        let u = unit.isEmpty ? "" : " " + unit
        let since = Self.dayLabel(firstKey)
        guard let goal else {
            let change = last.value - first.value
            return days.count < 2 || short ? "\(last.text)" : "\(last.text) · \(signed(change))\(u) since \(since)"
        }
        let down = goal.target < first.value
        if down {
            let left = last.value - goal.target
            let change = last.value - first.value
            return "\(last.text) · " + (short ? "" : "\(signed(change))\(u) since \(since) · ") + (left <= 0 ? "goal reached ✓" : "\(Measures.format(left))\(u) to go")
        }
        let best = series.values.map(\.value).max() ?? last.value
        let left = goal.target - best
        return "best \(Measures.format(best))\(u) · " + (left <= 0 ? "goal reached ✓" : "\(Measures.format(left))\(u) to go")
    }

    private static func signed(_ v: Double) -> String {
        v == 0 ? "±0" : (v > 0 ? "+" : "−") + Measures.format(abs(v))
    }

    private static func dayLabel(_ key: String) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: key) else { return key }
        return d.formatted(.dateTime.day().month(.abbreviated))
    }
}

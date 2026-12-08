import Foundation

/// Habits are notes in `Habits/`. A habit is done on a day when a journal entry from that day has
/// its tag: `Habits/Cold Shower.md` ↔ `#cold-shower` (a child like `#cold-shower/ice` counts too).
/// Ticking a day in the chart writes the tag into that day's entry, so it all stays in the notes.
public enum Habit {
    /// "Cold Shower" → "cold-shower"; nil when nothing usable is left.
    public static func tag(forName name: String) -> String? {
        var out = ""
        for ch in name.lowercased() {
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "-" { out.append(ch) }
            else if ch == " " || ch == "." || ch == "/", !out.hasSuffix("-") { out.append("-") }
        }
        while out.hasSuffix("-") { out.removeLast() }
        while out.hasPrefix("-") { out.removeFirst() }
        return out.contains(where: \.isLetter) ? out : nil
    }

    /// Days ("yyyy-MM-dd") whose journal entries carry `tag`.
    public static func days(tag: String, in entries: [EntryMeta], calendar: Calendar = .current) -> Set<String> {
        let key = TagParser.key(tag)
        var out = Set<String>()
        for e in entries where e.kind == .journal && e.tagKeysWithParents.contains(key) {
            out.insert(ActivityLog.dayKey(e.created, calendar: calendar))
        }
        return out
    }

    /// Days in a row ending today, or yesterday while today isn't done yet.
    public static func streak(_ days: Set<String>, today: Date = Date(), calendar: Calendar = .current) -> Int {
        var day = calendar.startOfDay(for: today)
        if !days.contains(ActivityLog.dayKey(day, calendar: calendar)) { day = calendar.date(byAdding: .day, value: -1, to: day)! }
        var n = 0
        while days.contains(ActivityLog.dayKey(day, calendar: calendar)) {
            n += 1
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        return n
    }

    /// How many of the last `span` days (today included) are done.
    public static func count(_ days: Set<String>, last span: Int, today: Date = Date(), calendar: Calendar = .current) -> Int {
        (0..<span).filter { i in
            days.contains(ActivityLog.dayKey(calendar.date(byAdding: .day, value: -i, to: today)!, calendar: calendar))
        }.count
    }

    /// Adds `#tag` at the end: on the last line when it holds only tags, else on a line of its own.
    public static func adding(tag: String, to body: String) -> String {
        var text = body
        while text.hasSuffix("\n") || text.hasSuffix(" ") { text.removeLast() }
        if text.isEmpty { return "#\(tag)\n" }
        let last = text.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let words = last.split(separator: " ")
        if !words.isEmpty, words.allSatisfy({ $0.hasPrefix("#") && $0.count > 1 }) { return text + " #\(tag)\n" }
        return text + "\n\n#\(tag)\n"
    }

    /// Takes `#tag` (and its children, any capitalization) out; a line left empty goes too.
    public static func removing(tag: String, from body: String) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: tag)
        let regex = try! NSRegularExpression(pattern: #"(?i)(^|[ \t])#"# + escaped + #"(/[\p{L}\p{N}_\-/]*)?(?![\p{L}\p{N}_\-])"#, options: [.anchorsMatchLines])
        var lines: [String] = []
        for line in body.components(separatedBy: "\n") {
            let ns = line as NSString
            let cut = regex.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: ns.length), withTemplate: "$1")
            if cut == line { lines.append(line); continue }
            let tidy = cut.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if !tidy.isEmpty { lines.append(tidy) }
        }
        // No run of blank lines left behind at the end.
        while lines.count > 1, lines[lines.count - 1].isEmpty, lines[lines.count - 2].isEmpty { lines.removeLast() }
        return lines.joined(separator: "\n")
    }
}

extension MoodScale {
    /// "mood/slightly-pleasant" (as typed, any case) → its step.
    public static func step(forTag name: String) -> (name: String, valence: Double)? {
        let key = TagParser.key(name)
        return (steps + legacySteps).first { "#" + key == tag($0.name).lowercased() }
    }

    /// "yyyy-MM-dd" → the valences of that day's #mood tags, from journal entries.
    public static func days(in entries: [EntryMeta], calendar: Calendar = .current) -> [String: [Double]] {
        var out: [String: [Double]] = [:]
        for e in entries where e.kind == .journal {
            for t in e.tags { if let s = step(forTag: t) { out[ActivityLog.dayKey(e.created, calendar: calendar), default: []].append(s.valence) } }
        }
        return out
    }

    /// The step nearest a valence, e.g. an average.
    public static func nearest(_ valence: Double) -> String {
        steps.min { abs($0.valence - valence) < abs($1.valence - valence) }!.name
    }
}

/// "3 a week", "daily", "20 a month", "24 this year": what a habit aims for, from a
/// `goal: …` line in its note. No line, no goal: a plain daily habit.
public struct HabitGoal: Equatable, Sendable {
    public enum Period: String, Sendable { case day, week, month, year, total }
    public var count: Int
    public var period: Period
    /// What's being counted, when it was said: "books" in "12 books this year".
    public var noun: String?

    public init(count: Int, period: Period, noun: String? = nil) {
        self.count = count
        self.period = period
        self.noun = noun
    }

    /// Words after the number that aren't a thing being counted.
    private static let notNouns: Set<String> = ["a", "an", "per", "this", "in", "every", "each", "times", "time", "x", "days",
                                                "day", "daily", "week", "weeks", "wk", "month", "months", "year", "years", "yr",
                                                "total", "sessions", "by", "before", "until", "of", "the"]

    nonisolated(unsafe) private static let lineRegex = try! NSRegularExpression(
        pattern: #"^[ \t]*(?:[-*][ \t]+)?[*_]{0,2}goal[*_]{0,2}[ \t]*:[*_]{0,2}[ \t]*(.+?)[ \t]*$"#, options: [.anchorsMatchLines, .caseInsensitive])

    /// The text after `goal:` on its line, if the note has one.
    public static func line(in body: String) -> String? {
        let ns = body as NSString
        guard let m = lineRegex.firstMatch(in: body, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    /// Reads "3 a week", "3x/week", "3 times per week", "daily", "every day", "20 a month",
    /// "24 this year", "24 in 2027", "once a week". nil when it can't tell.
    public static func parse(_ raw: String) -> HabitGoal? {
        let t = raw.lowercased().replacingOccurrences(of: "×", with: "x")
        if t.contains("daily") || t.contains("every day") || t.contains("each day") { return HabitGoal(count: 1, period: .day) }
        let words: [String: Int] = ["once": 1, "twice": 2, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7]
        var count: Int?
        if let r = t.range(of: #"\d+"#, options: .regularExpression) { count = Int(t[r]) }
        else { count = words.first { t.range(of: "\\b\($0.key)\\b", options: .regularExpression) != nil }?.value }
        guard let n = count, n > 0 else { return nil }
        let period: Period
        if t.range(of: #"week|wk"#, options: .regularExpression) != nil { period = .week }
        else if t.contains("month") { period = .month }
        else if t.range(of: #"year|yr|20\d\d"#, options: .regularExpression) != nil { period = .year }
        else if t.contains("day") { period = .day }
        // "100", "100 total", "100 runs": all time, no period. A unit (kg, km…) is a measurement, not a count.
        else if t.range(of: #"^\s*\d+\s*(total|times|runs|books|sessions|days|in total)?\s*$"#, options: .regularExpression) != nil { period = .total }
        else { return nil }
        if period == .day { return HabitGoal(count: 1, period: .day) }
        // "12 books this year": keep "books" so it reads back the same way.
        var noun: String?
        if let r = t.range(of: #"\d+[ \t]+[\p{L}]+"#, options: .regularExpression),
           let w = t[r].split(whereSeparator: { $0 == " " || $0 == "\t" }).last.map(String.init), !notNouns.contains(w) {
            noun = w
        }
        return HabitGoal(count: n, period: period, noun: noun)
    }

    /// "3 a week", "12 books this year" as Unspool writes it back.
    public var text: String {
        let n = counted
        switch period {
        case .day: return "daily"
        case .week: return "\(n) a week"
        case .month: return "\(n) a month"
        case .year: return "\(n) this year"
        case .total: return noun == nil ? "\(count) total" : n
        }
    }

    /// "12" or "12 books".
    private var counted: String { noun.map { "\(count) \($0)" } ?? "\(count)" }

    private func interval(containing date: Date, _ cal: Calendar) -> DateInterval {
        if period == .total { return DateInterval(start: .distantPast, end: cal.startOfDay(for: date).addingTimeInterval(86_400)) }
        let comp: Calendar.Component = [.day: .day, .week: .weekOfYear, .month: .month, .year: .year][period]!
        return cal.dateInterval(of: comp, for: date)!
    }

    private func done(in range: DateInterval, _ days: Set<String>, _ cal: Calendar) -> Int {
        if period == .total { return days.count }
        var n = 0
        var d = range.start
        while d < range.end {
            if days.contains(ActivityLog.dayKey(d, calendar: cal)) { n += 1 }
            d = cal.date(byAdding: .day, value: 1, to: d)!
        }
        return n
    }

    /// Periods in a row that met the goal, ending with this one (or the last one, while this one
    /// isn't met yet).
    public func streak(_ days: Set<String>, today: Date = Date(), calendar cal: Calendar = .current) -> Int {
        if period == .total { return 0 }
        var range = interval(containing: today, cal)
        if done(in: range, days, cal) < count { range = interval(containing: cal.date(byAdding: .day, value: -1, to: range.start)!, cal) }
        var n = 0
        while done(in: range, days, cal) >= count, n < 1000 {
            n += 1
            range = interval(containing: cal.date(byAdding: .day, value: -1, to: range.start)!, cal)
        }
        return n
    }

    /// "2 of 3 this week · 5-week streak", "7 of 24 this year · on track", "12-day streak".
    /// `since`: when the goal was set; a yearly pace counts from then, not from 1 January.
    /// `short`: for a sidebar row ("3 of 3 this month ✓ · 6-mo streak").
    public func summary(_ days: Set<String>, since: Date? = nil, short: Bool = false, today: Date = Date(), calendar cal: Calendar = .current) -> String {
        let range = interval(containing: today, cal)
        let got = done(in: range, days, cal)
        let s = streak(days, today: today, calendar: cal)
        switch period {
        case .day:
            return s > 0 ? "\(s)-day streak" : "No streak yet"
        case .week, .month:
            let unit = period == .week ? "week" : "month"
            let now = got >= count ? "\(count) of \(counted) this \(unit) ✓" : "\(got) of \(counted) this \(unit)"
            return s > 0 ? "\(now) · \(s)-\(short ? (period == .week ? "wk" : "mo") : unit) streak" : now
        case .year:
            let start = max(range.start, since.map { cal.startOfDay(for: $0) } ?? range.start)
            let elapsed = min(1, max(0, today.timeIntervalSince(start) / range.end.timeIntervalSince(start)))
            let expected = Int((Double(count) * elapsed).rounded(.down))
            let pace = got >= count ? "done ✓" : got >= expected ? "on track" : "\(expected - got) behind"
            return "\(got) of \(counted) this year · \(pace)"
        case .total:
            return got >= count ? "\(got) of \(counted) ✓" : "\(got) of \(counted)"
        }
    }
}

public enum GoalInput {
    private static let lead: Set<String> = ["daily", "every", "each", "once", "twice", "one", "two", "three", "four", "five",
                                            "six", "seven", "under", "below", "over", "above", "to", "at"]

    /// "Gym 3 a week" → ("Gym", "3 a week"); "Weight 70 kg" → ("Weight", "70 kg");
    /// "Meditate" → ("Meditate", nil). The goal is the shortest ending Unspool can read as one.
    public static func split(_ text: String) -> (name: String, goal: String?) {
        let words = text.split(separator: " ").map(String.init)
        guard words.count > 1 else { return (text.trimmingCharacters(in: .whitespaces), nil) }
        for i in 1..<words.count {
            let first = words[i].lowercased()
            guard first.first?.isNumber == true || lead.contains(first) else { continue }
            let rest = words[i...].joined(separator: " ")
            if HabitGoal.parse(rest) != nil || MeasureGoal.parse(rest) != nil {
                // "Read books - 12 this year": the dash (or colon) between them isn't part of the name.
                let name = words[..<i].joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -–—:,"))
                if !name.isEmpty { return (name, rest) }
            }
        }
        return (text.trimmingCharacters(in: .whitespaces), nil)
    }

    /// Text that reads like it meant a target but none could be read ("Gym e times a week", "Run 5km
    /// weekly"): worth a second look before it becomes a plain goal named all of that.
    public static func looksLikeTarget(_ text: String) -> Bool {
        let t = text.lowercased()
        let pattern = #"\d|\b(a|per|each|every|this|next)\s+(day|week|month|year)\b|\btimes\b|\b(daily|weekly|monthly|yearly)\b|\bx\s*(a|per)\b"#
        return t.range(of: pattern, options: .regularExpression) != nil
    }
}

extension Habit {
    /// A goal you log numbers for (`#weight 72.4 kg`, or `goal: 70 kg`): drawn as a line.
    public static func isMeasured(_ meta: EntryMeta, in entries: [EntryMeta]) -> Bool {
        guard let tag = tag(forName: meta.name) else { return false }
        return meta.goal.flatMap(MeasureGoal.parse) != nil || !Measures.series(tag: tag, in: entries).isEmpty
    }

    /// Where a goal stands: "2 of 3 this week · 5-week streak", "72.4 kg · 2.4 to go"; without a
    /// target, the daily streak and the last 30 days. `short` fits a sidebar row.
    public static func summary(for meta: EntryMeta, in entries: [EntryMeta], short: Bool = false) -> String {
        guard let tag = tag(forName: meta.name) else { return "" }
        if isMeasured(meta, in: entries) {
            return MeasureGoal.summary(Measures.series(tag: tag, in: entries), goal: meta.goal.flatMap(MeasureGoal.parse), short: short)
        }
        let days = Habit.days(tag: tag, in: entries)
        if let goal = meta.goal.flatMap(HabitGoal.parse) { return goal.summary(days, since: meta.created, short: short) }
        if days.isEmpty { return "nothing ticked yet" }
        let streak = Habit.streak(days)
        return (streak > 0 ? "\(streak)-day streak · " : "") + "\(Habit.count(days, last: 30)) of the last 30 days"
    }
}

// MARK: Nudges

extension HabitGoal {
    /// What to say on `date` (in the evening) when a nudge is worth sending, assuming nothing more
    /// gets ticked before then; nil when it isn't:
    /// - daily: not done yet that day;
    /// - a week or month: only when every day left is needed ("1 more this week, last day");
    /// - a year: behind pace, on Sundays only, so it doesn't nag;
    /// - a total: never.
    public func nudge(_ days: Set<String>, on date: Date, since: Date? = nil, calendar cal: Calendar = .current) -> String? {
        let today = ActivityLog.dayKey(date, calendar: cal)
        switch period {
        case .day:
            guard !days.contains(today) else { return nil }
            let s = Habit.streak(days, today: date, calendar: cal)
            return s > 0 ? "Not done yet today. Keep your \(s)-day streak going." : "Not done yet today."
        case .week, .month:
            let range = interval(containing: date, cal)
            let got = done(in: range, days, cal)
            let remaining = count - got
            let start = cal.startOfDay(for: date)
            let left = (cal.dateComponents([.day], from: start, to: range.end).day ?? 0)
            guard remaining > 0, remaining == left else { return nil }
            let unit = period == .week ? "week" : "month"
            return "\(remaining) more this \(unit)" + (left == 1 ? ", today's the last day." : ", one each day left.")
        case .year:
            guard cal.component(.weekday, from: date) == 1 else { return nil }
            let summary = summary(days, since: since, today: date, calendar: cal)
            guard let behind = summary.range(of: #"\d+ behind"#, options: .regularExpression) else { return nil }
            return "\(summary[behind]) pace this year."
        case .total:
            return nil
        }
    }
}

extension Habit {
    /// A goal's nudge for `date` (see `HabitGoal.nudge`); nil for goals without a count to keep.
    public static func nudge(for meta: EntryMeta, in entries: [EntryMeta], on date: Date, calendar: Calendar = .current) -> String? {
        guard meta.kind == .habit, let tag = tag(forName: meta.name), !isMeasured(meta, in: entries),
              let goal = meta.goal.flatMap(HabitGoal.parse) else { return nil }
        return goal.nudge(days(tag: tag, in: entries, calendar: calendar), on: date, since: meta.created, calendar: calendar)
    }
}

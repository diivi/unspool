import Foundation

/// Words written per day, for the contribution chart and the streak.
/// Stored in `<folder>/.unspool/activity.json` so it travels with the folder.
public struct ActivityLog: Codable, Sendable, Equatable {
    public var version = 1
    /// "yyyy-MM-dd" (local) → words added that day.
    public var days: [String: Int] = [:]

    public init(days: [String: Int] = [:]) {
        self.days = days
    }

    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    public func words(on date: Date, calendar: Calendar = .current) -> Int {
        days[Self.dayKey(date, calendar: calendar)] ?? 0
    }

    public mutating func add(words: Int, on date: Date, calendar: Calendar = .current) {
        guard words > 0 else { return }
        days[Self.dayKey(date, calendar: calendar), default: 0] += words
    }

    /// Consecutive days with writing, ending today. If nothing is written yet today,
    /// the streak still counts back from yesterday (it isn't broken until the day ends).
    public func streak(today: Date = Date(), calendar: Calendar = .current) -> Int {
        var day = calendar.startOfDay(for: today)
        if words(on: day, calendar: calendar) == 0 {
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        var count = 0
        while words(on: day, calendar: calendar) > 0 {
            count += 1
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        return count
    }

    /// First-run history: credit each journal entry's words to the day it was created.
    public static func backfill(from entries: [EntryMeta], calendar: Calendar = .current) -> ActivityLog {
        var log = ActivityLog()
        for e in entries where e.kind == .journal {
            log.add(words: max(e.wordCount, 1), on: e.created, calendar: calendar)
        }
        return log
    }

    /// Chart shade 0–4. 750 words ≈ "morning pages".
    public static func level(forWords w: Int) -> Int {
        switch w {
        case ..<1: return 0
        case ..<250: return 1
        case ..<500: return 2
        case ..<750: return 3
        default: return 4
        }
    }
}

/// Each device writes only its own file in `<folder>/.unspool/` and reads everyone's, so two
/// devices syncing the folder (Mac and iPhone through iCloud) never overwrite each other's words.
/// The Mac's file is `activity.json`, as before; others are `activity-<device>.json`.
public final class ActivityStore {
    /// This device's file.
    public let url: URL
    private let dir: URL
    private var own: ActivityLog
    private var others: ActivityLog
    /// Every device's words added together: what the chart and the streak show.
    public private(set) var log: ActivityLog

    /// Loads the logs, or builds one from `entries` the first time a folder is opened.
    /// `device` nil means `activity.json`.
    public init(vault: Vault, device: String? = nil) {
        dir = vault.appDataDir
        let file = dir.appendingPathComponent(device.map { "activity-\($0).json" } ?? "activity.json")
        url = file
        if Self.anyLog(in: dir) {
            own = Self.read(file) ?? ActivityLog()
            others = Self.sum(of: Self.files(in: dir).filter { $0.lastPathComponent != file.lastPathComponent })
        } else {
            own = ActivityLog.backfill(from: vault.entries)
            others = ActivityLog()
        }
        log = ActivityLog()
        log = combined()
        if !Self.anyLog(in: dir), !own.days.isEmpty { save() }
    }

    public func add(words: Int, on date: Date = Date()) {
        guard words > 0 else { return }
        own.add(words: words, on: date)
        log = combined()
        save()
    }

    /// Picks up words other devices wrote since. True when anything changed.
    @discardableResult
    public func reloadOthers() -> Bool {
        let fresh = Self.sum(of: Self.files(in: dir).filter { $0.lastPathComponent != url.lastPathComponent })
        guard fresh != others else { return false }
        others = fresh
        log = combined()
        return true
    }

    public func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try? enc.encode(own).write(to: url, options: .atomic)
    }

    private func combined() -> ActivityLog {
        var out = own
        for (day, words) in others.days { out.days[day, default: 0] += words }
        return out
    }

    private static func isLogName(_ name: String) -> Bool {
        name.hasPrefix("activity") && name.hasSuffix(".json")
    }

    private static func files(in dir: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter(isLogName).sorted().map { dir.appendingPathComponent($0) }
    }

    /// Also counts a log iCloud hasn't downloaded yet (".activity.json.icloud"), so a second
    /// device never rebuilds history the first one already recorded.
    private static func anyLog(in dir: URL) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.contains { isLogName($0) || ($0.hasPrefix(".activity") && $0.hasSuffix(".json.icloud")) }
    }

    private static func read(_ url: URL) -> ActivityLog? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ActivityLog.self, from: data)
    }

    private static func sum(of urls: [URL]) -> ActivityLog {
        var out = ActivityLog()
        for url in urls {
            guard let log = read(url) else { continue }
            for (day, words) in log.days { out.days[day, default: 0] += words }
        }
        return out
    }
}

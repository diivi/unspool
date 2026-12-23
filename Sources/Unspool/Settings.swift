import AppKit

/// UserDefaults-backed preferences. Plain static properties, no observation machinery.
enum Settings {
    private static let d = UserDefaults.standard

    static var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Unspool"
    }

    static var folder: URL {
        get {
            if let path = d.string(forKey: "folderPath"), !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            return docs.appendingPathComponent(appName, isDirectory: true)
        }
        set { d.set(newValue.path, forKey: "folderPath") }
    }

    /// "sans", "serif", "mono", or "random:<Family Name>".
    static var font: String {
        get { d.string(forKey: "font") ?? "sans" }
        set { d.set(newValue, forKey: "font") }
    }

    /// The writing's size, for every note (markdown can't store a size per word).
    static let fontSizes: [CGFloat] = [16, 18, 20, 22, 24, 26]

    /// Folded headings per note (its file path → the headings' lines), so folds survive reopening.
    static func folds(for path: String) -> [String] {
        (d.dictionary(forKey: "foldedHeadings") as? [String: [String]])?[path] ?? []
    }

    static func setFolds(_ lines: [String], for path: String) {
        var all = d.dictionary(forKey: "foldedHeadings") as? [String: [String]] ?? [:]
        all[path] = lines.isEmpty ? nil : lines
        d.set(all, forKey: "foldedHeadings")
    }

    /// Always one of `fontSizes` (a size from the short-lived zoom levels snaps to the nearest).
    static var fontSize: CGFloat {
        get {
            let v = d.double(forKey: "fontSize")
            guard v > 0 else { return 18 }
            return fontSizes.min { abs($0 - CGFloat(v)) < abs($1 - CGFloat(v)) }!
        }
        set { d.set(Double(newValue), forKey: "fontSize") }
    }

    /// nil = follow the system, otherwise "light" / "dark".
    static var theme: String? {
        get { d.string(forKey: "theme") }
        set { d.set(newValue, forKey: "theme") }
    }

    /// How song, video, link and place cards sit in a note: "inline" (at the text's left edge),
    /// "centered" (the default) or "full" (the whole text width).
    static var cardLayout: String {
        get { d.string(forKey: "cardLayout") ?? "centered" }
        set { d.set(newValue, forKey: "cardLayout") }
    }

    /// Widest a card gets in the inline and centered layouts (points); dragging a card's right edge sets it.
    static var cardWidth: CGFloat {
        get { let w = d.double(forKey: "cardWidth"); return w > 0 ? CGFloat(w) : 560 }
        set { d.set(Double(newValue), forKey: "cardWidth") }
    }
    static let minCardWidth: CGFloat = 280

    /// Inline: the middle of a picture or card lines up with the text beside it.
    static func inlineBaselineOffset(height: CGFloat, fontSize: CGFloat) -> NSPoint {
        guard cardLayout == "inline" else { return .zero }
        let mid = NSFont.systemFont(ofSize: fontSize).capHeight / 2
        return NSPoint(x: 0, y: -(height / 2 - mid).rounded())
    }

    static var sidebarVisible: Bool {
        get { d.bool(forKey: "sidebarVisible") }
        set { d.set(newValue, forKey: "sidebarVisible") }
    }

    /// "updated", "created" or "name".
    /// Which chart the sidebar shows: "journal", "mood" or "habit:<name>".
    static var chartView: String {
        get { d.string(forKey: "chartView") ?? "journal" }
        set { d.set(newValue, forKey: "chartView") }
    }

    /// Whether the Linked from / Similar footer under a note is unfolded.
    static var footerOpen: Bool {
        get { d.bool(forKey: "footerOpen") }
        set { d.set(newValue, forKey: "footerOpen") }
    }

    static var sort: String {
        get { d.string(forKey: "sort") ?? "updated" }
        set { d.set(newValue, forKey: "sort") }
    }

    static var timerMinutes: Int {
        get { let v = d.integer(forKey: "timerMinutes"); return v > 0 ? v : 15 }
        set { d.set(newValue, forKey: "timerMinutes") }
    }

    /// Just the page: no word count or streak in the title, no linked/similar line under a journal
    /// note, and the bar under the page fades away while you type.
    static var quietPage: Bool {
        get { d.bool(forKey: "quietPage") }
        set { d.set(newValue, forKey: "quietPage"); NotificationCenter.default.post(name: quietChanged, object: nil) }
    }

    /// The writing streak ("6-day streak") in the title, the sidebar and reminders. Goals keep theirs.
    static var showStreaks: Bool {
        get { d.object(forKey: "showStreaks") as? Bool ?? true }
        set { d.set(newValue, forKey: "showStreaks"); NotificationCenter.default.post(name: quietChanged, object: nil) }
    }

    static let quietChanged = Notification.Name("UnspoolQuietChanged")

    static var typewriter: Bool {
        get { d.bool(forKey: "typewriter") }
        set { d.set(newValue, forKey: "typewriter") }
    }

    static var liveMarkdown: Bool {
        get { d.object(forKey: "liveMarkdown") as? Bool ?? true }
        set { d.set(newValue, forKey: "liveMarkdown") }
    }

    /// Hide # ** [[ ]] … except on the line being edited.
    /// Fix the word just typed when it's a slip of a common English word.
    static var autocorrect: Bool {
        get { d.object(forKey: "autocorrect") as? Bool ?? true }
        set { d.set(newValue, forKey: "autocorrect") }
    }

    static var hideMarkup: Bool {
        get { d.object(forKey: "hideMarkup") as? Bool ?? true }
        set { d.set(newValue, forKey: "hideMarkup") }
    }

    static var lockEnabled: Bool {
        get { d.bool(forKey: "lockEnabled") }
        set { d.set(newValue, forKey: "lockEnabled") }
    }

    /// Minutes in the background before locking. 0 = immediately.
    static var lockAfterMinutes: Int {
        get { d.object(forKey: "lockAfterMinutes") as? Int ?? 5 }
        set { d.set(newValue, forKey: "lockAfterMinutes") }
    }

    // MARK: Appearance

    /// The #tag color: "violet" (the default), "blue", "green", "pink", "orange", "graphite" or "system".
    static var accent: String {
        get { d.string(forKey: "tagAccent") ?? "violet" }
        set { d.set(newValue, forKey: "tagAccent") }
    }

    // MARK: Notifications (all off until turned on)

    static var dailyReminder: Bool {
        get { d.bool(forKey: "dailyReminder") }
        set { d.set(newValue, forKey: "dailyReminder") }
    }

    /// Minutes after midnight.
    static var dailyReminderTime: Int {
        get { d.object(forKey: "dailyReminderTime") as? Int ?? 21 * 60 }
        set { d.set(newValue, forKey: "dailyReminderTime") }
    }

    /// Not on days something's already been written.
    static var dailyReminderSkipIfWritten: Bool {
        get { d.object(forKey: "dailyReminderSkipIfWritten") as? Bool ?? true }
        set { d.set(newValue, forKey: "dailyReminderSkipIfWritten") }
    }

    static var goalNudges: Bool {
        get { d.bool(forKey: "goalNudges") }
        set { d.set(newValue, forKey: "goalNudges") }
    }

    static var goalNudgeTime: Int {
        get { d.object(forKey: "goalNudgeTime") as? Int ?? 19 * 60 }
        set { d.set(newValue, forKey: "goalNudgeTime") }
    }

    /// Goals (by key) that never nudge.
    static var mutedGoals: Set<String> {
        get { Set(d.stringArray(forKey: "mutedGoals") ?? []) }
        set { d.set(newValue.sorted(), forKey: "mutedGoals") }
    }

    // MARK: Welcome and tour

    /// The welcome has been through (or wasn't needed: Unspool was set up before it existed).
    static var onboarded: Bool {
        get { d.bool(forKey: "onboarded") }
        set { d.set(newValue, forKey: "onboarded") }
    }

    /// The first launch: no folder chosen yet and never welcomed. UNSPOOL_WELCOME=1 forces it (tests).
    static var needsWelcome: Bool {
        if ProcessInfo.processInfo.environment["UNSPOOL_WELCOME"] == "1" { return true }
        if onboarded { return false }
        if d.string(forKey: "folderPath") != nil { onboarded = true; return false }
        return true
    }

    /// The tour chapter to pick up from (nil: not started or finished).
    static var tourStep: Int? {
        get { d.object(forKey: "tourStep") as? Int }
        set { d.set(newValue, forKey: "tourStep") }
    }

    /// Chapters done, by id.
    static var tourDone: Set<String> {
        get { Set(d.stringArray(forKey: "tourDone") ?? []) }
        set { d.set(newValue.sorted(), forKey: "tourDone") }
    }

    /// When the tour was first started: notes, goals and people created after it, while it ran, are the tour's.
    static var tourStarted: Date? {
        get { d.object(forKey: "tourStarted") as? Date }
        set { d.set(newValue, forKey: "tourStarted") }
    }

    /// `created` times (seconds since 1970) of what was made during the tour, so it can be binned at the end.
    static var tourMade: [Double] {
        get { d.array(forKey: "tourMade") as? [Double] ?? [] }
        set { d.set(newValue, forKey: "tourMade") }
    }
}

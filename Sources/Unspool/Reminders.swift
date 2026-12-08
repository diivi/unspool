import AppKit
import UnspoolCore
import UserNotifications

/// Reminders, all off until turned on in Settings:
/// - the daily one ("Write today?"), at its time, skipped on days something's written (if chosen);
/// - goal nudges, one notification at their time listing the goals that need that day.
///
/// macOS only shows what's been handed to it in advance, so the next week is scheduled, and
/// rescheduled whenever notes change (writing today takes today's reminder off).
@MainActor
enum Reminders {
    private static let center = UNUserNotificationCenter.current()
    private static let days = 7
    private static var pending: DispatchWorkItem?
    private weak static var model: AppModel?

    static func start(model: AppModel) {
        self.model = model
        NotificationCenter.default.addObserver(forName: AppModel.indexChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { rescheduleSoon() }
        }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { rescheduleSoon() }
        }
        reschedule()
    }

    static var anyOn: Bool { Settings.dailyReminder || Settings.goalNudges }

    /// Asks macOS once; `done(true)` when notifications may be shown.
    static func requestPermission(_ done: @escaping @MainActor (Bool) -> Void) {
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { done(granted) } }
        }
    }

    /// Whether notifications are allowed, denied in System Settings, or not asked yet.
    static func status(_ done: @escaping @MainActor (UNAuthorizationStatus) -> Void) {
        center.getNotificationSettings { s in
            let status = s.authorizationStatus
            DispatchQueue.main.async { MainActor.assumeIsolated { done(status) } }
        }
    }

    static func rescheduleSoon() {
        pending?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { reschedule() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    static func reschedule() {
        center.removePendingNotificationRequests(withIdentifiers: identifiers())
        guard anyOn, let model else { return }
        for request in requests(model: model) { center.add(request) }
    }

    /// Every identifier Unspool may have scheduled (so all can be taken back).
    private static func identifiers() -> [String] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        return (-1...days).flatMap { i -> [String] in
            let key = ActivityLog.dayKey(cal.date(byAdding: .day, value: i, to: today)!)
            return ["unspool.daily.\(key)", "unspool.goals.\(key)"]
        }
    }

    static func requests(model: AppModel, now: Date = Date()) -> [UNNotificationRequest] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let entries = model.vault.entries
        let log = model.activity.log
        var out: [UNNotificationRequest] = []
        for i in 0..<days {
            let day = cal.date(byAdding: .day, value: i, to: today)!
            let key = ActivityLog.dayKey(day)
            if Settings.dailyReminder, let fire = time(Settings.dailyReminderTime, on: day), fire > now {
                let wrote = i == 0 && log.words(on: day) > 0
                if !(wrote && Settings.dailyReminderSkipIfWritten) {
                    // The streak is only known for today and tomorrow; later days get the plain line
                    // (they're rescheduled with the real one as notes change).
                    let streak = i == 0 ? log.streak(today: now) : i == 1 && log.words(on: today) > 0 ? log.streak(today: now) : 0
                    out.append(request("unspool.daily.\(key)", at: fire, daily(streak: streak, wroteToday: wrote)))
                }
            }
            if Settings.goalNudges, let fire = time(Settings.goalNudgeTime, on: day), fire > now,
               let content = goals(on: fire, entries: entries) {
                out.append(request("unspool.goals.\(key)", at: fire, content))
            }
        }
        return out
    }

    private static func time(_ minutes: Int, on day: Date) -> Date? {
        Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
    }

    private static func request(_ id: String, at date: Date, _ content: UNNotificationContent) -> UNNotificationRequest {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return UNNotificationRequest(identifier: id, content: content,
                                     trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
    }

    static func daily(streak: Int, wroteToday: Bool) -> UNMutableNotificationContent {
        let c = UNMutableNotificationContent()
        c.title = wroteToday ? "Anything else today?" : "Write today?"
        c.body = streak > 0 && !wroteToday && Settings.showStreaks ? "Keep your \(streak)-day streak going. One line counts."
            : "A few lines about today, whatever's on your mind."
        c.sound = .default
        c.userInfo = ["open": "today"]
        return c
    }

    /// One notification for every goal that needs that day, or nil when none does.
    static func goals(on date: Date, entries: [EntryMeta]) -> UNMutableNotificationContent? {
        let muted = Settings.mutedGoals
        let due = entries.filter { $0.kind == .habit && !muted.contains($0.key) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .compactMap { meta in Habit.nudge(for: meta, in: entries, on: date).map { (meta.name, $0) } }
        guard !due.isEmpty else { return nil }
        let c = UNMutableNotificationContent()
        if due.count == 1 {
            c.title = due[0].0
            c.body = due[0].1
            c.userInfo = ["goal": due[0].0]
        } else {
            c.title = "Goals for today"
            c.body = due.map { "\($0.0): \($0.1)" }.joined(separator: "\n")
            c.userInfo = ["open": "goals"]
        }
        c.sound = .default
        return c
    }

    /// Shows one now, so Settings can preview what it looks like.
    static func sendPreview(_ content: UNNotificationContent) {
        center.add(UNNotificationRequest(identifier: "unspool.preview.\(UUID().uuidString)", content: content, trigger: nil))
    }
}

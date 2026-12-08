import AppKit
import UnspoolCore

/// Owns the open folder (vault index + activity log) and tells views when the index changes.
@MainActor
final class AppModel {
    static let indexChanged = Notification.Name("UnspoolIndexChanged")

    private(set) var vault: Vault
    private(set) var activity: ActivityStore
    private var postScheduled = false

    init(folder: URL) {
        let v = Vault(root: folder)
        v.ensureDirectories()
        v.scan()
        vault = v
        activity = ActivityStore(vault: v)
        WidgetPublisher.publishSoon(activity.log)
        Self.trimMemorySoon()
    }

    func switchFolder(to folder: URL) {
        let v = Vault(root: folder)
        v.ensureDirectories()
        v.scan()
        vault = v
        activity = ActivityStore(vault: v)
        Settings.folder = folder
        indexDidChange()
        Self.trimMemorySoon()
    }

    /// Reading many files (scan, full-text search) or swapping a long entry leaves freed
    /// memory that malloc keeps dirty in case it's needed again. At quiet moments, hand it
    /// back to macOS so the footprint reflects what's actually in use.
    private static var trimItem: DispatchWorkItem?
    static func trimMemorySoon(after delay: TimeInterval = 1.5) {
        trimItem?.cancel()
        let item = DispatchWorkItem { malloc_zone_pressure_relief(nil, 0) }
        trimItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Coalesced: many changes in one run-loop turn produce one notification.
    func indexDidChange() {
        WidgetPublisher.publishSoon(activity.log)
        guard !postScheduled else { return }
        postScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.postScheduled = false
            NotificationCenter.default.post(name: Self.indexChanged, object: self)
        }
    }

    /// Newest journal entry created today, if any.
    func todaysEntry() -> EntryMeta? {
        let cal = Calendar.current
        return vault.entries.filter { $0.kind == .journal && cal.isDateInToday($0.created) }
            .max { $0.created < $1.created }
    }
}

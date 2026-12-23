import UnspoolCore
import Foundation
import Observation
import WidgetKit

/// The journal folder and its index. The folder is Unspool's iCloud container (shown as "Unspool"
/// in iCloud Drive, the same folder Mac Unspool uses); without iCloud it's on this iPhone only.
@MainActor @Observable
final class Store {
    enum Location: Equatable { case iCloud, local }

    nonisolated static let containerID = "iCloud.in.divyansh.unspool"

    private(set) var vault: Vault?
    private(set) var activity: ActivityStore?
    private(set) var location: Location = .local
    /// Bumped whenever the index changes. Views that read it refresh.
    private(set) var revision = 0
    /// Files iCloud is still bringing down.
    private(set) var downloading = 0

    /// Called after files change on disk (iCloud brought a newer version, or another app wrote).
    @ObservationIgnored var onFilesChanged: [UUID: () -> Void] = [:]
    @ObservationIgnored private var query: NSMetadataQuery?
    @ObservationIgnored private var rescanItem: DispatchWorkItem?
    @ObservationIgnored private var lastWidget = WidgetData()

    var entries: [EntryMeta] {
        _ = revision
        return vault?.entries ?? []
    }

    // MARK: Start

    func start() async {
        guard vault == nil else { return }
        // Asking for the container can take a moment the first time (it's created then).
        let container = await Task.detached {
            FileManager.default.url(forUbiquityContainerIdentifier: Store.containerID)
        }.value
        let root: URL
        if let container {
            root = container.appendingPathComponent("Documents", isDirectory: true)
            location = .iCloud
        } else {
            root = URL.documentsDirectory.appendingPathComponent("Unspool", isDirectory: true)
            location = .local
        }
        let v = Vault(root: root)
        v.ensureDirectories()
        v.scan()
        vault = v
        activity = ActivityStore(vault: v, device: Settings.deviceID)
        revision += 1
        if location == .iCloud { startQuery() }
        publishWidget()
    }

    // MARK: iCloud

    /// Watches the container: starts downloading anything not on this iPhone yet, picks up
    /// changes from other devices, and settles edit conflicts.
    private func startQuery() {
        let q = NSMetadataQuery()
        q.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        q.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            NotificationCenter.default.addObserver(forName: name, object: q, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.queryChanged() }
            }
        }
        query = q
        q.start()
    }

    private func queryChanged() {
        guard let q = query else { return }
        q.disableUpdates()
        var pending = 0
        for case let item as NSMetadataItem in q.results {
            guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL else { continue }
            let status = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String
            if status != NSMetadataUbiquitousItemDownloadingStatusCurrent {
                pending += 1
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
            if item.value(forAttribute: NSMetadataUbiquitousItemHasUnresolvedConflictsKey) as? Bool == true {
                resolveConflicts(at: url)
            }
        }
        q.enableUpdates()
        if downloading != pending { downloading = pending }
        scheduleRescan()
    }

    /// Two devices edited the same note before syncing. iCloud picked one; the text only
    /// the other had is added at the end, so nothing written is lost.
    private func resolveConflicts(at url: URL) {
        guard let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !versions.isEmpty else { return }
        if url.pathExtension.lowercased() == "md", let vault, let kind = vault.kind(for: url),
           let current = try? String(contentsOf: url, encoding: .utf8) {
            let (front, body) = FrontmatterCodec.split(current)
            var merged = body
            for v in versions {
                // Not here yet or unreadable: leave the conflict for a later try, or its text would be lost.
                guard let other = try? String(contentsOf: v.url, encoding: .utf8) else { return }
                let missing = FrontmatterCodec.split(other).1.components(separatedBy: "\n\n")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && !merged.contains($0) }
                if !missing.isEmpty {
                    if !merged.hasSuffix("\n") { merged += "\n" }
                    merged += "\n" + missing.joined(separator: "\n\n") + "\n"
                }
            }
            if merged != body {
                do { try save(url: url, kind: kind, body: merged, front: front) } catch { return }
            }
        } else if url.pathExtension.lowercased() == "md" {
            return
        }
        for v in versions { v.isResolved = true }
        try? NSFileVersion.removeOtherVersionsOfItem(at: url)
    }

    // MARK: Index

    func scheduleRescan(after delay: TimeInterval = 0.3) {
        rescanItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.rescan() }
        rescanItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func rescan() {
        guard let vault else { return }
        let before = vault.entries
        vault.scan()
        let othersChanged = activity?.reloadOthers() ?? false
        if vault.entries != before || othersChanged {
            revision += 1
            publishWidget()
        }
        for callback in onFilesChanged.values { callback() }
    }

    func indexDidChange() {
        revision += 1
        publishWidget()
    }

    // MARK: Files

    /// Writes through a file coordinator, so iCloud never uploads a half-written note.
    @discardableResult
    func save(url: URL, kind: EntryKind, body: String, front: Frontmatter?) throws -> (EntryMeta, Frontmatter) {
        guard let vault else { throw CocoaError(.fileNoSuchFile) }
        var result: Result<(EntryMeta, Frontmatter), Error> = .failure(CocoaError(.fileWriteUnknown))
        var coordination: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordination) { _ in
            result = Result { try vault.save(url: url, kind: kind, body: body, front: front) }
        }
        if let coordination { throw coordination }
        return try result.get()
    }

    func load(_ url: URL) throws -> (Frontmatter?, String) {
        var result: Result<String, Error> = .failure(CocoaError(.fileReadUnknown))
        var coordination: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordination) { u in
            result = Result { try String(contentsOf: u, encoding: .utf8) }
        }
        if let coordination { throw coordination }
        return FrontmatterCodec.split(try result.get())
    }

    func trash(_ meta: EntryMeta) throws {
        guard let vault else { return }
        do {
            try vault.trash(meta)
        } catch {
            // Some folders have no Trash: delete instead (the caller already asked).
            var coordination: NSError?
            var failure: Error?
            NSFileCoordinator().coordinate(writingItemAt: meta.url, options: .forDeleting, error: &coordination) { u in
                do { try FileManager.default.removeItem(at: u) } catch { failure = error }
            }
            if let e = coordination ?? failure { throw e }
            vault.remove(url: meta.url)
        }
        indexDidChange()
    }

    /// Creates a person's note (empty) if there isn't one, and returns it.
    func person(named raw: String) -> EntryMeta? {
        guard let vault else { return nil }
        let name = Vault.sanitize(raw)
        guard !name.isEmpty else { return nil }
        if let existing = vault.entry(named: name) { return existing }
        let url = vault.url(forName: name, kind: .person)
        guard let (meta, _) = try? save(url: url, kind: .person, body: "", front: nil) else { return nil }
        indexDidChange()
        return meta
    }

    /// "- 2026-12-04 14:02 — text" at the end of a person's note (the Mac's quick dump).
    func appendDump(_ text: String, to person: EntryMeta) throws {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: Date())
        let stamp = String(format: "%04d-%02d-%02d %02d:%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!)
        let (front, body) = try load(person.url)
        let sep = body.isEmpty || body.hasSuffix("\n") ? "" : "\n"
        try save(url: person.url, kind: .person, body: body + sep + "- \(stamp) — \(text)\n", front: front)
        indexDidChange()
    }

    /// Adds a paragraph to the end of today's entry, creating it if needed (Siri, Shortcuts).
    func appendToToday(_ text: String) throws {
        guard let vault else { return }
        if let today = todaysEntry() {
            let (front, body) = try load(today.url)
            let sep = body.isEmpty ? "" : (body.hasSuffix("\n\n") ? "" : body.hasSuffix("\n") ? "\n" : "\n\n")
            let (meta, _) = try save(url: today.url, kind: .journal, body: body + sep + text + "\n", front: front)
            activity?.add(words: max(0, meta.wordCount - today.wordCount))
        } else {
            let url = vault.url(forName: vault.uniqueName(Vault.defaultEntryName()), kind: .journal)
            let (meta, _) = try save(url: url, kind: .journal, body: text + "\n", front: Frontmatter(created: Date()))
            activity?.add(words: meta.wordCount)
        }
        indexDidChange()
    }

    // MARK: Queries

    /// Newest journal entry created today.
    func todaysEntry() -> EntryMeta? {
        let cal = Calendar.current
        return entries.filter { $0.kind == .journal && cal.isDateInToday($0.created) }.max { $0.created < $1.created }
    }

    func entry(at url: URL) -> EntryMeta? { vault?.entry(at: url) }

    // MARK: Widgets

    func publishWidget() {
        guard let log = activity?.log else { return }
        var data = WidgetData()
        data.streak = log.streak()
        data.wordsToday = log.words(on: Date())
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        for back in 0..<140 {
            guard let day = cal.date(byAdding: .day, value: -back, to: today) else { continue }
            let w = log.words(on: day)
            if w > 0 { data.days[WidgetData.dayKey(day)] = w }
        }
        data.lastEntryName = entries.filter { $0.kind == .journal }.max { $0.updated < $1.updated }?.name
        var compare = lastWidget
        compare.updated = .distantPast
        guard compare != data else { return }
        lastWidget = data
        data.updated = Date()
        data.save()
        WidgetCenter.shared.reloadAllTimelines()
    }
}

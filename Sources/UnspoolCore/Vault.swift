import Foundation

public enum EntryKind: String, Sendable {
    case journal
    case person
    /// A habit you track: `Habits/Gym.md`, counted by the `#gym` tag in journal entries.
    case habit
}

/// What the app keeps in memory per entry. The full text is only loaded for the open entry.
public struct EntryMeta: Sendable, Equatable {
    public var url: URL
    public var kind: EntryKind
    public var created: Date
    public var updated: Date
    public var wordCount: Int
    /// Keys (see `LinkParser.key`) of the notes this entry links to. Embeds excluded.
    public var links: Set<String>
    /// File names of embedded attachments (`![[photo.png]]`).
    public var embeds: Set<String>
    /// `#topics` as typed, one per key.
    public var tags: Set<String>
    public var preview: String
    /// A habit's `goal: 3 a week` line, as written (habits only).
    public var goal: String?
    /// Values logged after tags, `#weight 72.4 kg`: tag key → value (the last one in the note).
    public var measures: [String: Measure] = [:]
    /// Pinned to the top of the list (`pinned: true` in the frontmatter).
    public var pinned = false
    /// What's in it, for the list's filter: photos, videos, audio, pdfs, places, songs, moods.
    public var contents: Set<String> = []

    public var name: String { Vault.displayName(url.deletingPathExtension().lastPathComponent) }
    public var key: String { LinkParser.key(name) }

    public init(url: URL, kind: EntryKind, created: Date, updated: Date, wordCount: Int,
                links: Set<String>, embeds: Set<String>, tags: Set<String> = [], preview: String) {
        self.url = url
        self.kind = kind
        self.created = created
        self.updated = updated
        self.wordCount = wordCount
        self.links = links
        self.embeds = embeds
        self.tags = tags
        self.preview = preview
    }

    public init(url: URL, kind: EntryKind, created: Date, updated: Date, wordCount: Int,
                links: Set<String>, embeds: Set<String>, tags: Set<String> = [], preview: String, goal: String?) {
        self.init(url: url, kind: kind, created: created, updated: updated, wordCount: wordCount,
                  links: links, embeds: embeds, tags: tags, preview: preview)
        self.goal = goal
    }
}

public enum VaultError: LocalizedError {
    case invalidName
    case nameTaken(String)

    public var errorDescription: String? {
        switch self {
        case .invalidName: return "That name can't be used."
        case .nameTaken(let n): return "A note named “\(n)” already exists."
        }
    }
}

/// One folder of markdown files:
///
///     <root>/*.md              journal entries
///     <root>/People/*.md       people
///     <root>/Goals/*.md        goals and habits (each tracked by its tag, see `Habit`)
///     <root>/attachments/      pasted / dropped files
///     <root>/.unspool/          app data (activity log)
public final class Vault {
    public let root: URL
    public private(set) var entries: [EntryMeta] = []

    public var peopleDir: URL { root.appendingPathComponent("People", isDirectory: true) }
    public var habitsDir: URL { root.appendingPathComponent("Goals", isDirectory: true) }
    public var attachmentsDir: URL { root.appendingPathComponent("attachments", isDirectory: true) }
    public var appDataDir: URL { root.appendingPathComponent(".unspool", isDirectory: true) }

    private let fm = FileManager.default

    public init(root: URL) {
        self.root = root.resolvingSymlinksInPath().standardizedFileURL
    }

    public func ensureDirectories() {
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    // MARK: Index

    public func scan() {
        adoptOldHabitsFolder()
        var result: [EntryMeta] = []
        for (dir, kind) in [(root, EntryKind.journal), (peopleDir, .person), (habitsDir, .habit)] {
            guard let urls = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else { continue }
            for found in urls where found.pathExtension.lowercased() == "md" {
                // Rebuild from `dir` so every URL shares the root's spelling (/var vs /private/var).
                let url = dir.appendingPathComponent(found.lastPathComponent)
                if let meta = Self.readMeta(url: url, kind: kind) { result.append(meta) }
            }
        }
        entries = result
    }

    /// Goals were briefly kept in `Habits/` (7 Dec 2026): their notes move to `Goals/`, never
    /// over a file already there.
    private func adoptOldHabitsFolder() {
        let old = root.appendingPathComponent("Habits", isDirectory: true)
        guard let names = try? fm.contentsOfDirectory(atPath: old.path) else { return }
        try? fm.createDirectory(at: habitsDir, withIntermediateDirectories: true)
        for name in names where !name.hasPrefix(".") {
            let to = habitsDir.appendingPathComponent(name)
            if !fm.fileExists(atPath: to.path) { try? fm.moveItem(at: old.appendingPathComponent(name), to: to) }
        }
        if (try? fm.contentsOfDirectory(atPath: old.path).filter { !$0.hasPrefix(".") }.isEmpty) == true {
            try? fm.removeItem(at: old)
        }
    }

    /// Which kind of entry a file is, by location. nil for files the vault doesn't index.
    public func kind(for url: URL) -> EntryKind? {
        guard url.pathExtension.lowercased() == "md", !url.lastPathComponent.hasPrefix(".") else { return nil }
        let dir = Self.canonicalPath(url.deletingLastPathComponent())
        if dir == Self.canonicalPath(root) { return .journal }
        if dir == Self.canonicalPath(peopleDir) { return .person }
        if dir == Self.canonicalPath(habitsDir) { return .habit }
        return nil
    }

    /// Path with symlinks resolved and the /private prefix dropped, for comparing locations.
    public static func canonicalPath(_ url: URL) -> String {
        var p = url.resolvingSymlinksInPath().standardizedFileURL.path
        if p.hasPrefix("/private/") { p.removeFirst("/private".count) }
        return p
    }

    /// The URL for `url`'s file name inside the vault (so it compares equal to indexed URLs).
    public func vaultURL(for url: URL) -> URL? {
        switch kind(for: url) {
        case .journal: return root.appendingPathComponent(url.lastPathComponent)
        case .person: return peopleDir.appendingPathComponent(url.lastPathComponent)
        case .habit: return habitsDir.appendingPathComponent(url.lastPathComponent)
        case nil: return nil
        }
    }

    public static func readMeta(url: URL, kind: EntryKind) -> EntryMeta? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let (front, body) = FrontmatterCodec.split(text)
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let fileCreated = values?.creationDate ?? Date()
        let fileModified = values?.contentModificationDate ?? fileCreated
        return makeMeta(url: url, kind: kind, body: body,
                        created: front?.created ?? fileCreated,
                        updated: front?.updated ?? fileModified, pinned: front?.isPinned ?? false)
    }

    public static func makeMeta(url: URL, kind: EntryKind, body: String, created: Date, updated: Date, pinned: Bool = false) -> EntryMeta {
        var links = Set<String>()
        var embeds = Set<String>()
        for l in LinkParser.links(in: body) {
            if l.isEmbed, isAttachmentName(l.target) { embeds.insert(l.target) } else { links.insert(l.key) }
        }
        var meta = EntryMeta(url: url, kind: kind, created: created, updated: updated,
                             wordCount: TextStats.bodyWordCount(body), links: links, embeds: embeds,
                             tags: TagParser.tags(inBody: body), preview: TextStats.preview(body, skipping: Vault.displayName(url.deletingPathExtension().lastPathComponent)),
                             goal: kind == .habit ? HabitGoal.line(in: body) : nil)
        if kind == .journal { meta.measures = Measures.values(inBody: body) }
        meta.pinned = pinned
        meta.contents = contents(body: body, embeds: embeds, tags: meta.tags)
        return meta
    }

    public static let contentKinds: [(key: String, title: String)] = [
        ("photos", "Photos"), ("videos", "Videos"), ("audio", "Audio"), ("pdfs", "PDFs"),
        ("places", "Places"), ("songs", "Songs"), ("moods", "Moods"),
    ]

    static func contents(body: String, embeds: Set<String>, tags: Set<String>) -> Set<String> {
        var out = Set<String>()
        for name in embeds {
            switch (name as NSString).pathExtension.lowercased() {
            case "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tif", "tiff", "bmp": out.insert("photos")
            case "mov", "mp4", "m4v", "3gp": out.insert("videos")
            case "m4a", "mp3", "wav", "aac", "caf", "aif", "aiff", "flac": out.insert("audio")
            case "pdf": out.insert("pdfs")
            default: break
            }
        }
        if body.contains("📍"), !Place.lines(in: body).isEmpty { out.insert("places") }
        if body.contains("🎵"), !Song.lines(in: body).isEmpty { out.insert("songs") }
        if tags.contains(where: { TagParser.key($0).hasPrefix("mood") }) { out.insert("moods") }
        return out
    }

    /// `![[x]]` is an attachment when x has a file extension other than .md.
    public static func isAttachmentName(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return !ext.isEmpty && ext != "md"
    }

    /// Pins or unpins a note: `pinned: true` in its frontmatter. Its `updated` stays as it was.
    @discardableResult
    public func setPinned(_ pinned: Bool, at url: URL) throws -> EntryMeta? {
        guard var meta = entry(at: url) else { return nil }
        let text = try String(contentsOf: url, encoding: .utf8)
        let (front, body) = FrontmatterCodec.split(text)
        var header = front ?? Frontmatter(created: meta.created, updated: meta.updated)
        guard header.isPinned != pinned else { return meta }
        header.isPinned = pinned
        try FrontmatterCodec.join(header, body: body).write(to: url, atomically: true, encoding: .utf8)
        meta.pinned = pinned
        upsert(meta)
        return meta
    }

    public func upsert(_ meta: EntryMeta) {
        if let i = entries.firstIndex(where: { $0.url == meta.url }) { entries[i] = meta } else { entries.append(meta) }
    }

    public func remove(url: URL) {
        entries.removeAll { $0.url == url }
    }

    public func entry(at url: URL) -> EntryMeta? {
        entries.first { $0.url == url }
    }

    /// Resolves a link target to an entry. People win over journal entries on a name clash.
    public func entry(named name: String) -> EntryMeta? {
        let key = LinkParser.key(name)
        return entries.first { $0.key == key && $0.kind == .person } ?? entries.first { $0.key == key }
    }

    public func backlinks(to name: String) -> [EntryMeta] {
        let key = LinkParser.key(name)
        // A habit is also "linked" from every note with its tag.
        let tag = entries.first { $0.key == key && $0.kind == .habit }.flatMap { Habit.tag(forName: $0.name) }
        return entries.filter { e in
            e.key != key && (e.links.contains(key) || tag.map { e.tagKeysWithParents.contains($0) } ?? false)
        }
    }

    // MARK: Reading & writing

    public func load(_ url: URL) throws -> (Frontmatter?, String) {
        FrontmatterCodec.split(try String(contentsOf: url, encoding: .utf8))
    }

    /// Writes `body` with frontmatter. Keeps `created` and unknown keys from `front`,
    /// sets `updated` to `now`. Returns the refreshed index entry.
    @discardableResult
    public func save(url: URL, kind: EntryKind, body: String, front: Frontmatter?, now: Date = Date()) throws -> (EntryMeta, Frontmatter) {
        // Whole seconds, matching what the frontmatter can hold, so re-reading the
        // file gives back an identical index entry.
        let now = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970))
        let body = Self.trimmingTrailingSpaces(body)
        var header = front ?? Frontmatter()
        if header.created == nil {
            let values = try? url.resourceValues(forKeys: [.creationDateKey])
            header.created = Date(timeIntervalSince1970: floor((values?.creationDate ?? now).timeIntervalSince1970))
        }
        header.updated = now
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FrontmatterCodec.join(header, body: body).write(to: url, atomically: true, encoding: .utf8)
        let meta = Self.makeMeta(url: url, kind: kind, body: body, created: header.created!, updated: now, pinned: header.isPinned)
        upsert(meta)
        return (meta, header)
    }

    /// The note without spaces or tabs at its very end (the space left after a picked
    /// [[link]] so you can keep typing shouldn't end up in the file). Lines inside are kept as typed.
    public static func trimmingTrailingSpaces(_ body: String) -> String {
        var end = body.endIndex
        while end > body.startIndex, " \t".contains(body[body.index(before: end)]) { end = body.index(before: end) }
        return String(body[..<end])
    }

    /// "Lisbon trip" when the note's first line is the heading "# Lisbon trip"; nil otherwise.
    public static func leadingHeading(_ body: String) -> String? {
        guard let first = body.split(separator: "\n", omittingEmptySubsequences: true)
            .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        let line = first.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("# ") else { return nil }
        var title = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
        while title.hasSuffix("#") { title = String(title.dropLast()).trimmingCharacters(in: .whitespaces) }
        return title.isEmpty ? nil : title
    }

    // MARK: Names

    /// Turns user input into a safe file name: no slashes or colons, no leading dot, trimmed.
    public static func sanitize(_ raw: String) -> String {
        var s = fileStem(raw).replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
            .replacingOccurrences(of: "|", with: "-")
            .replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        if s.lowercased().hasSuffix(".md") { s = String(s.dropLast(3)) }
        return displayName(String(s.prefix(200)).trimmingCharacters(in: .whitespaces))
    }

    // An automatic name's time: "10:53" in Unspool, "10.53" in the file (a file name can't hold a
    // colon). Only names of exactly that shape, so "1.55 kg eaten" stays as typed.
    private static let autoTime = #"^(\d{1,2}(?:st|nd|rd|th) [A-Z][a-z]+ \d{4}, \d{2})[.:](\d{2}(?: \d+)?)$"#

    /// The name Unspool shows for a file name: "7th December 2026, 10.53" → "…, 10:53".
    public static func displayName(_ stem: String) -> String {
        stem.replacingOccurrences(of: autoTime, with: "$1:$2", options: .regularExpression)
    }

    /// The file name for a name Unspool shows: "7th December 2026, 10:53" → "…, 10.53".
    public static func fileStem(_ name: String) -> String {
        name.replacingOccurrences(of: autoTime, with: "$1.$2", options: .regularExpression)
    }

    /// Names are unique across journal and people, ignoring case.
    public func isNameTaken(_ name: String, except url: URL? = nil) -> Bool {
        let key = LinkParser.key(name)
        return entries.contains { $0.key == key && $0.url != url }
    }

    public func uniqueName(_ base: String) -> String {
        var name = base
        var n = 2
        while isNameTaken(name) || fm.fileExists(atPath: root.appendingPathComponent(Self.fileStem(name) + ".md").path)
                || fm.fileExists(atPath: peopleDir.appendingPathComponent(Self.fileStem(name) + ".md").path)
                || fm.fileExists(atPath: habitsDir.appendingPathComponent(Self.fileStem(name) + ".md").path) {
            name = "\(base) \(n)"
            n += 1
        }
        return name
    }

    public func url(forName name: String, kind: EntryKind) -> URL {
        let file = Self.fileStem(name) + ".md"
        return switch kind {
        case .journal: root.appendingPathComponent(file)
        case .person: peopleDir.appendingPathComponent(file)
        case .habit: habitsDir.appendingPathComponent(file)
        }
    }

    static let monthNames = ["January", "February", "March", "April", "May", "June", "July",
                             "August", "September", "October", "November", "December"]

    /// A new note's name: its day in words and the time, "7th December 2026, 10:53" (saved as
    /// "10.53": a file name can't hold a colon). "… 2" only if two notes start in the same minute, see `uniqueName`.
    public static func defaultEntryName(_ date: Date = Date()) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let d = c.day!
        let suffix = (11...13).contains(d % 100) ? "th" : [1: "st", 2: "nd", 3: "rd"][d % 10] ?? "th"
        return "\(d)\(suffix) \(monthNames[c.month! - 1]) \(c.year!), " + String(format: "%02d:%02d", c.hour!, c.minute!)
    }

    /// Whether a name is still the automatic one, "7th December 2026, 10.53", "7th December 2026"
    /// or the older "2026-12-04 13.34" (any with " 2" when taken), so it can follow the note's date.
    public static func isDefaultName(_ name: String) -> Bool {
        let months = monthNames.joined(separator: "|")
        return name.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}\.\d{2}( \d+)?$"#, options: .regularExpression) != nil
            || name.range(of: #"^\d{1,2}(st|nd|rd|th) ("# + months + #") \d{4}(, \d{2}[.:]\d{2})?( \d+)?$"#, options: .regularExpression) != nil
    }

    // MARK: Rename & trash

    /// Renames an entry's file and rewrites `[[links]]` to it in every other file.
    /// `skipping` is the open entry: the editor rewrites that one in memory.
    /// Link rewrites don't touch `updated`.
    public func rename(_ meta: EntryMeta, to rawName: String, skipping: URL? = nil) throws -> (EntryMeta, [URL]) {
        let newName = Self.sanitize(rawName)
        guard !newName.isEmpty else { throw VaultError.invalidName }
        if newName == meta.name { return (meta, []) }
        if isNameTaken(newName, except: meta.url) { throw VaultError.nameTaken(newName) }

        let newURL = meta.url.deletingLastPathComponent().appendingPathComponent(Self.fileStem(newName) + ".md")
        if newURL.path.lowercased() != meta.url.path.lowercased(), fm.fileExists(atPath: newURL.path) {
            throw VaultError.nameTaken(newName)
        }
        try fm.moveItem(at: meta.url, to: newURL)
        var renamed = meta
        renamed.url = newURL
        if let i = entries.firstIndex(where: { $0.url == meta.url }) { entries[i] = renamed }

        var rewritten: [URL] = []
        for source in backlinks(to: meta.name) where source.url != skipping && source.url != newURL {
            guard let text = try? String(contentsOf: source.url, encoding: .utf8) else { continue }
            let (out, n) = LinkParser.rewrite(text, from: meta.name, to: newName)
            guard n > 0 else { continue }
            try out.write(to: source.url, atomically: true, encoding: .utf8)
            if let m = Self.readMeta(url: source.url, kind: source.kind) { upsert(m) }
            rewritten.append(source.url)
        }
        return (renamed, rewritten)
    }

    public func trash(_ meta: EntryMeta) throws {
        try fm.trashItem(at: meta.url, resultingItemURL: nil)
        remove(url: meta.url)
    }

    // MARK: Attachments

    public func attachmentURL(named name: String) -> URL {
        attachmentsDir.appendingPathComponent(name)
    }

    /// "photo.png" → "photo 2.png" when taken.
    public func uniqueAttachmentName(_ raw: String) -> String {
        let clean = Self.sanitize(raw).isEmpty ? "file" : raw.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "|", with: "-")
            .replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        let ext = (clean as NSString).pathExtension
        let base = (clean as NSString).deletingPathExtension
        var name = clean
        var n = 2
        while fm.fileExists(atPath: attachmentURL(named: name).path) {
            name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            n += 1
        }
        return name
    }

    /// Copies a file into attachments/ and returns the name to embed.
    public func importAttachment(from source: URL) throws -> String {
        try fm.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
        if source.deletingLastPathComponent().standardizedFileURL.path == attachmentsDir.standardizedFileURL.path {
            return source.lastPathComponent
        }
        let name = uniqueAttachmentName(source.lastPathComponent)
        try fm.copyItem(at: source, to: attachmentURL(named: name))
        return name
    }

    public func writeAttachment(_ data: Data, preferredName: String) throws -> String {
        try fm.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
        let name = uniqueAttachmentName(preferredName)
        try data.write(to: attachmentURL(named: name), options: .atomic)
        return name
    }

    /// Files in attachments/ that no entry embeds. `extraEmbeds` covers the open, unsaved entry.
    public func unusedAttachments(extraEmbeds: Set<String> = []) -> [URL] {
        guard let files = try? fm.contentsOfDirectory(at: attachmentsDir, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles]) else { return [] }
        var used = extraEmbeds
        for e in entries { used.formUnion(e.embeds) }
        let usedLower = Set(used.map { $0.lowercased() })
        return files.filter { file in
            // A handwriting page's strokes (Page.drawing) belong to its picture (Page.png).
            let name = file.pathExtension.lowercased() == "drawing"
                ? file.deletingPathExtension().lastPathComponent + ".png" : file.lastPathComponent
            return !usedLower.contains(name.lowercased())
        }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

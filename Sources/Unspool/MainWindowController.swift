import AppKit
import UnspoolCore
import QuickLookUI

/// The one window. Coordinates editor, sidebar, panels and the lock; every menu
/// command lands here through the responder chain.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation,
    QLPreviewPanelDataSource {
    let model: AppModel
    let editor: EditorViewController
    let sidebar: SidebarViewController
    private let split = NSSplitViewController()
    /// The glass toolbar: title and subtitle, timer, +, New Entry, sidebar.
    private(set) var chrome: WindowToolbar!
    private var sidebarItem: NSSplitViewItem!
    private(set) var lock: LockController!
    private var watcher: FolderWatcher?
    private var picker: PickerPanel?
    private var prompt: PromptPanel?
    private var memories: MemoriesPanel?
    private var searchTask: Task<Void, Never>?
    private var previewURL: URL?

    init(model: AppModel) {
        self.model = model
        editor = EditorViewController(model: model)
        sidebar = SidebarViewController(model: model)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Theme.background
        window.minSize = NSSize(width: 560, height: 360)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        super.init(window: window)

        editor.host = self
        sidebar.host = self
        editor.onEntryChanged = { [weak self] in
            guard let self else { return }
            self.sidebar.show(kind: self.editor.entry.kind)
            self.sidebar.syncSelection()
        }

        let editorItem = NSSplitViewItem(viewController: editor)
        editorItem.minimumThickness = 420
        sidebarItem = NSSplitViewItem(viewController: sidebar)
        sidebarItem.canCollapse = true
        sidebarItem.minimumThickness = SidebarViewController.width
        sidebarItem.maximumThickness = SidebarViewController.width
        sidebarItem.holdingPriority = .defaultHigh
        sidebarItem.isCollapsed = !Settings.sidebarVisible
        split.splitView.dividerStyle = .thin
        split.splitView.isVertical = true
        split.addSplitViewItem(editorItem)
        split.addSplitViewItem(sidebarItem)

        // A plain container, so the lock overlay can sit above both panes.
        let container = NSViewController()
        container.view = NSView()
        container.addChild(split)
        split.view.frame = container.view.bounds
        split.view.autoresizingMask = [.width, .height]
        container.view.addSubview(split.view)
        window.contentViewController = container
        window.setContentSize(NSSize(width: 1100, height: 760))
        window.center()
        window.setFrameAutosaveName("UnspoolMain")
        window.delegate = self

        // The glass toolbar replaces the old bar under the text.
        chrome = WindowToolbar(splitView: split.splitView)
        chrome.addMenu = { [weak self] in self?.makeAddMenu() ?? NSMenu() }
        chrome.titleView.makeMenu = { [weak self] in self?.makeTitleMenu() }
        chrome.titleView.onDate = { [weak self] view in self?.showDatePopover(below: view) }
        window.toolbar = chrome.toolbar
        window.toolbarStyle = .unified
        _ = editor.view
        editor.chrome = chrome
        editor.refreshChrome()

        lock = LockController(host: self)
        NotificationCenter.default.addObserver(self, selector: #selector(indexChanged(_:)), name: AppModel.indexChanged, object: nil)
        startWatching()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func indexChanged(_ n: Notification) {
        sidebar.reload()
        editor.refreshFooter()
        editor.updateStats()
    }

    // MARK: Folder watching

    private func startWatching() {
        watcher?.stop()
        watcher = FolderWatcher(path: model.vault.root.path) { [weak self] paths in
            MainActor.assumeIsolated { self?.filesChanged(paths) }
        }
    }

    private func filesChanged(_ paths: [String]) {
        let vault = model.vault
        var changed = false
        var openChanged = false
        for path in Set(paths) {
            let url = URL(fileURLWithPath: path)
            guard let vurl = vault.vaultURL(for: url), let kind = vault.kind(for: url) else { continue }
            if FileManager.default.fileExists(atPath: vurl.path) {
                if let meta = Vault.readMeta(url: vurl, kind: kind), meta != vault.entry(at: vurl) {
                    vault.upsert(meta)
                    changed = true
                }
            } else if vault.entry(at: vurl) != nil {
                vault.remove(url: vurl)
                changed = true
            }
            if vurl == editor.entry.url { openChanged = true }
        }
        if openChanged { editor.reloadFromDiskIfUnchanged() }
        if changed { model.indexDidChange() }
    }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Hide instead of close, so a Raycast hotkey brings it back instantly.
        editor.adoptHeadingName()
        editor.saveNow()
        sender.orderOut(nil)
        return false
    }

    func windowDidResignKey(_ notification: Notification) { editor.adoptHeadingName(); editor.saveNow() }

    // Full screen is for writing: the toolbar slides away with the menu bar.
    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposed: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions {
        proposed.union([.fullScreen, .autoHideMenuBar, .autoHideToolbar])
    }

    func windowDidEnterFullScreen(_ notification: Notification) { editor.updatePadding() }
    func windowDidExitFullScreen(_ notification: Notification) { editor.updatePadding() }

    func closePanels() {
        picker?.dismiss()
        picker = nil
        prompt?.dismiss()
        prompt = nil
        memories?.dismiss()
        memories = nil
        editor.autocomplete.dismiss()
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { QLPreviewPanel.shared().orderOut(nil) }
    }

    private var isLocked: Bool { lock.isLocked }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return true }
        if isLocked { return action == #selector(lockNow(_:)) }
        switch action {
        case #selector(toggleTypewriter(_:)): item.state = Settings.typewriter ? .on : .off
        case #selector(toggleAutocorrect(_:)): item.state = Settings.autocorrect ? .on : .off
        case #selector(toggleLiveMarkdown(_:)): item.state = Settings.liveMarkdown ? .on : .off
        case #selector(toggleHideMarkup(_:)):
            item.state = Settings.hideMarkup ? .on : .off
            return Settings.liveMarkdown
        case #selector(toggleLockEnabled(_:)): item.state = Settings.lockEnabled ? .on : .off
        case #selector(setLockAfter(_:)):
            item.state = Settings.lockAfterMinutes == item.tag ? .on : .off
            return Settings.lockEnabled
        case #selector(lockNow(_:)): return Settings.lockEnabled
        case #selector(toggleHistory(_:)): item.title = sidebarItem.isCollapsed ? "Show Sidebar" : "Hide Sidebar"
        case #selector(toggleTimer(_:)): item.title = editor.isTimerRunning ? "Stop Timer" : "Start Timer"
        case #selector(setFontSans(_:)): item.state = Settings.font == "sans" ? .on : .off
        case #selector(setFontSerif(_:)): item.state = Settings.font == "serif" ? .on : .off
        case #selector(setFontMono(_:)): item.state = Settings.font == "mono" ? .on : .off
        case #selector(setFontRounded(_:)): item.state = Settings.font == "rounded" ? .on : .off
        case #selector(setFontRandom(_:)): item.state = .off
        case #selector(revealInFinder(_:)), #selector(moveToTrash(_:)): return editor.entry.url != nil
        case #selector(newEntry(_:)): return !isOnBlankNewNote
        default: break
        }
        return true
    }

    // MARK: Entries

    /// ⌘N and the compose button. Greyed out while the open note is a new, still empty one
    /// (like Notes): there's nothing to make a fresh one from.
    @objc func newEntry(_ sender: Any?) {
        guard !isOnBlankNewNote else { return }
        editor.newEntry()
    }

    var isOnBlankNewNote: Bool {
        editor.entry.url == nil && editor.entry.kind == .journal && editor.textView.string.isEmpty
    }

    @objc func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        item.action == #selector(newEntry(_:)) ? !isOnBlankNewNote : true
    }
    @objc func openToday(_ sender: Any?) { editor.openToday() }

    @objc func newPerson(_ sender: Any?) {
        showPrompt(title: "NEW PERSON", placeholder: "Name") { [weak self] text in
            guard let self else { return nil }
            let name = Vault.sanitize(text)
            if name.isEmpty { return "Type a name." }
            if let existing = self.model.vault.entry(named: name) {
                self.editor.open(existing)
                return nil
            }
            if let meta = self.createPerson(named: name) {
                self.sidebar.show(kind: .person)
                self.editor.open(meta)
            }
            return nil
        }
    }

    @discardableResult
    func createPerson(named raw: String) -> EntryMeta? {
        let vault = model.vault
        let name = Vault.sanitize(raw)
        guard !name.isEmpty else { return nil }
        if let existing = vault.entry(named: name), existing.kind == .person { return existing }
        let unique = vault.isNameTaken(name) ? vault.uniqueName(name) : name
        let url = vault.url(forName: unique, kind: .person)
        guard let (meta, _) = try? vault.save(url: url, kind: .person, body: "", front: nil) else { NSSound.beep(); return nil }
        model.indexDidChange()
        return meta
    }

    /// An empty journal note with this name, for a [[link]] to something that didn't exist yet; it shows up
    /// in the sidebar right away. An existing note with the name is returned as is.
    @discardableResult
    func createNote(named raw: String) -> EntryMeta? {
        let vault = model.vault
        let name = Vault.sanitize(raw)
        guard !name.isEmpty else { return nil }
        if let existing = vault.entry(named: name) { return existing }
        let url = vault.url(forName: name, kind: .journal)
        guard let (meta, _) = try? vault.save(url: url, kind: .journal, body: "", front: nil) else { NSSound.beep(); return nil }
        model.indexDidChange()
        return meta
    }

    @objc func renameCurrent(_ sender: Any?) { renameEntry(nil) }

    /// nil renames the open entry.
    func renameEntry(_ meta: EntryMeta?) {
        let current = meta?.name ?? editor.entry.name
        showPrompt(title: "RENAME", placeholder: "Name", value: current) { [weak self] text in
            guard let self else { return nil }
            do {
                try self.editor.rename(meta, to: text)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
    }

    @objc func revealInFinder(_ sender: Any?) {
        if let url = editor.entry.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    @objc func openFolderInFinder(_ sender: Any?) {
        NSWorkspace.shared.open(model.vault.root)
    }

    @objc func moveToTrash(_ sender: Any?) { editor.trashCurrent() }

    func trash(_ meta: EntryMeta) {
        if meta.url == editor.entry.url {
            editor.trashCurrent()
        } else {
            do { try model.vault.trash(meta) } catch { NSSound.beep() }
            model.indexDidChange()
        }
    }

    @objc func changeFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.message = "Choose the folder for your entries. Existing .md files in it will show up."
        panel.directoryURL = model.vault.root.deletingLastPathComponent()
        panel.beginSheetModal(for: window!) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.useFolder(url)
        }
    }

    func useFolder(_ url: URL) {
        editor.saveNow()
        model.switchFolder(to: url)
        startWatching()
        editor.newEntry()
        editor.openToday()
        sidebar.reload()
    }

    // MARK: Attachments

    @objc func attachFile(_ sender: Any?) {
        #if UNSPOOL_HARNESS
        if ProcessInfo.processInfo.environment["UNSPOOL_CLIPS"] == "1" { return } // recording clips: nothing personal
        #endif
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Attach"
        panel.beginSheetModal(for: window!) { [weak self] response in
            guard let self, response == .OK else { return }
            var names: [String] = []
            for url in panel.urls {
                if let n = try? self.model.vault.importAttachment(from: url) { names.append(n) }
            }
            if !names.isEmpty { self.editor.insertAttachments(names, at: self.editor.textView.selectedRange().location) }
        }
    }

    @objc func cleanUpAttachments(_ sender: Any?) {
        editor.saveNow()
        let open = editor.textView.textStorage.map(DocumentCodec.embeds(in:)) ?? []
        let unused = model.vault.unusedAttachments(extraEmbeds: open)
        let alert = NSAlert()
        if unused.isEmpty {
            alert.messageText = "No unused attachments"
            alert.informativeText = "Every file in attachments/ is used by an entry."
            alert.beginSheetModal(for: window!)
            return
        }
        alert.messageText = "Move \(unused.count) unused attachment\(unused.count == 1 ? "" : "s") to the Trash?"
        let names = unused.prefix(12).map(\.lastPathComponent).joined(separator: "\n")
        alert.informativeText = "No entry embeds these files:\n\n" + names + (unused.count > 12 ? "\n…and \(unused.count - 12) more" : "")
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window!) { response in
            guard response == .alertFirstButtonReturn else { return }
            for url in unused { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        }
    }

    // MARK: Quick Look

    func quickLook(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { NSSound.beep(); return }
        previewURL = url
        let panel = QLPreviewPanel.shared()!
        if panel.isVisible { panel.reloadData() } else { panel.makeKeyAndOrderFront(nil) }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { previewURL != nil }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = self }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        previewURL = nil
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { previewURL == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { previewURL as NSURL? }
    }

    // MARK: Quick open (⌘K)

    @objc func quickOpen(_ sender: Any?) {
        closePanels()
        let p = PickerPanel(placeholder: "Search or create…   #tag for tags", width: 560)
        p.onQuery = { [weak self] q in self?.updateQuickOpen(q) }
        p.onCancel = { [weak self] in self?.closePanels() }
        p.onChoose = { [weak self] item in
            guard let self else { return }
            self.closePanels()
            switch item.payload {
            case .entry(let url): if let m = self.model.vault.entry(at: url) { self.editor.open(m) }
            case .text(let name): self.editor.newEntry(kind: .journal, name: name)
            case .createPerson(let name): if let m = self.createPerson(named: name) { self.editor.open(m) }
            case .createNote(let name): self.editor.newEntry(kind: .journal, name: name)
            }
        }
        picker = p
        updateQuickOpen("")
        p.showCentered(over: window!)
    }

    private func nameItems(_ query: String) -> [PickerItem] {
        Fuzzy.rank(model.vault.entries, query: query, limit: query.isEmpty ? 10 : 8).map { m in
            PickerItem(title: m.name, subtitle: m.preview.isEmpty ? SidebarViewController.shortDate(m.updated) : m.preview,
                       symbol: m.kind == .person ? "person" : "doc.text", payload: .entry(m.url))
        }
    }

    private func updateQuickOpen(_ query: String) {
        guard let p = picker else { return }
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.hasPrefix("#") {
            p.setItems(tagItems(String(q.dropFirst())), preselect: true, emptyHint: "No notes tagged \(q)")
            return
        }
        var items = nameItems(query)
        func withCreate(_ list: [PickerItem]) -> [PickerItem] {
            let clean = Vault.sanitize(q)
            guard !clean.isEmpty, model.vault.entry(named: clean) == nil else { return list }
            return list + [PickerItem(title: "New entry “\(clean)”", subtitle: "⏎ to create", symbol: "plus", payload: .text(clean))]
        }
        p.setItems(withCreate(items), preselect: true, emptyHint: "")
        guard q.count >= 2 else { return }

        // Full text: every word, any order, read from disk off the main thread (nothing cached).
        // Most recently edited notes first, so the first 20 hits are the ones you want.
        let words = TextSearch.words(q)
        let already = Set(items.compactMap { if case .entry(let u) = $0.payload { return u } else { return nil } })
        let candidates = model.vault.entries.filter { !already.contains($0.url) }
            .sorted { $0.updated > $1.updated }.map { ($0.url, $0.kind) }
        searchTask = Task.detached(priority: .userInitiated) {
            var hits: [(URL, EntryKind, String)] = []
            for (url, kind) in candidates {
                if Task.isCancelled { return }
                guard TextSearch.fileMatches(url, words: words) else { continue }
                hits.append((url, kind, TextSearch.snippet(in: url, words: words)))
                if hits.count >= 20 { break }
            }
            let found = hits
            await MainActor.run { [weak self] in
                guard let self, let p = self.picker, p.query.trimmingCharacters(in: .whitespaces) == q else { return }
                items += found.map { url, kind, line in
                    PickerItem(title: Vault.displayName(url.deletingPathExtension().lastPathComponent), subtitle: line,
                               symbol: kind == .person ? "person" : "text.magnifyingglass", payload: .entry(url), highlight: words)
                }
                p.setItems(withCreate(items), preselect: true)
            }
        }
    }

    /// "#dri" → notes with a tag (or nested part of one) starting with "dri", newest first.
    private func tagItems(_ prefix: String) -> [PickerItem] {
        let key = TagParser.key(prefix)
        func matches(_ tag: String) -> Bool { key.isEmpty || tag.hasPrefix(key) || tag.split(separator: "/").contains { $0.hasPrefix(key) } }
        return model.vault.entries.filter { $0.tagKeysWithParents.contains(where: matches) }
            .sorted { $0.updated > $1.updated }.prefix(40).map { m in
                // The preview usually holds the tags already; otherwise list the matching ones.
                let tags = m.tags.filter { matches(TagParser.key($0)) }.sorted().map { "#" + $0 }.joined(separator: " ")
                let showsTags = m.preview.range(of: "#" + key, options: .caseInsensitive) != nil
                return PickerItem(title: m.name, subtitle: m.preview.isEmpty ? tags : showsTags ? m.preview : tags + " · " + m.preview,
                                  symbol: m.kind == .person ? "person" : "number", payload: .entry(m.url),
                                  highlight: key.isEmpty ? [] : ["#" + key])
            }
    }

    // MARK: Quick dump (⌘⇧D)

    @objc func quickDump(_ sender: Any?) {
        closePanels()
        let p = PickerPanel(placeholder: "Note about who?", width: 420)
        let refresh: (String) -> Void = { [weak self, weak p] query in
            guard let self, let p else { return }
            let people = self.model.vault.entries.filter { $0.kind == .person }
            var items: [PickerItem] = Fuzzy.rank(people, query: query, limit: 8).map { m in
                PickerItem(title: m.name, subtitle: m.preview, symbol: "person", payload: .entry(m.url))
            }
            let clean = Vault.sanitize(query)
            if !clean.isEmpty, self.model.vault.entry(named: clean)?.kind != .person {
                items.append(PickerItem(title: "New person “\(clean)”", subtitle: "", symbol: "person.badge.plus",
                                        payload: .createPerson(clean)))
            }
            p.setItems(items, preselect: true, emptyHint: "Type a name")
        }
        p.onQuery = refresh
        p.onCancel = { [weak self] in self?.closePanels() }
        p.onChoose = { [weak self] item in
            guard let self else { return }
            self.closePanels()
            var person: EntryMeta?
            switch item.payload {
            case .entry(let url): person = self.model.vault.entry(at: url)
            case .createPerson(let name): person = self.createPerson(named: name)
            case .text, .createNote: break
            }
            guard let person else { return }
            self.showPrompt(title: "NOTE ABOUT \(person.name.uppercased())", placeholder: "What's on your mind about them?") { [weak self] text in
                let line = text.trimmingCharacters(in: .whitespaces)
                if line.isEmpty { return nil }
                self?.appendDump(line, to: person)
                return nil
            }
        }
        picker = p
        refresh("")
        p.showCentered(over: window!)
    }

    private func appendDump(_ text: String, to person: EntryMeta) {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: Date())
        let stamp = String(format: "%04d-%02d-%02d %02d:%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!)
        let line = "- \(stamp) — \(text)"
        if editor.entry.url == person.url {
            let tv = editor.textView!
            let end = tv.string.utf16.count
            let needsNewline = end > 0 && !tv.string.hasSuffix("\n")
            tv.replace(NSRange(location: end, length: 0),
                       with: NSAttributedString(string: (needsNewline ? "\n" : "") + line + "\n", attributes: editor.styler.baseAttributes),
                       selectAfter: false)
            editor.saveNow()
        } else {
            guard let (front, body) = try? model.vault.load(person.url) else { NSSound.beep(); return }
            let sep = body.isEmpty || body.hasSuffix("\n") ? "" : "\n"
            _ = try? model.vault.save(url: person.url, kind: .person, body: body + sep + line + "\n", front: front)
            model.indexDidChange()
        }
        editor.flash("Added to \(person.name)")
    }

    func showPrompt(title: String, placeholder: String, examples: [String] = [], value: String = "", submit: @escaping (String) -> String?) {
        prompt?.dismiss()
        let p = PromptPanel(title: title, placeholder: placeholder, value: value)
        if !examples.isEmpty { p.rotatePlaceholder(examples) }
        p.onSubmit = submit
        p.onClose = { [weak self, weak p] in
            guard let self else { return }
            if self.prompt === p { self.prompt = nil }
            self.window?.makeFirstResponder(self.editor.textView)
        }
        prompt = p
        p.show(over: window!)
    }

    // MARK: View

    /// Opens the sidebar on the notes tagged `key`.
    func showTag(_ key: String) {
        if sidebarItem.isCollapsed { toggleHistory(nil) }
        sidebar.showTag(key)
    }

    @objc func toggleHistory(_ sender: Any?) {
        let show = sidebarItem.isCollapsed
        Settings.sidebarVisible = show
        if show { sidebar.reload() }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            sidebarItem.animator().isCollapsed = !show
        }
    }

    /// Opens the sidebar with the cursor in its search field.
    @objc func searchNotes(_ sender: Any?) {
        if sidebarItem.isCollapsed { toggleHistory(nil) }
        sidebar.focusSearch()
    }

    /// The bar's size button: the sizes, ticked, then Bigger / Smaller.
    @objc func showSizeMenu(_ sender: Any?) {
        guard let button = sender as? NSView else { return }
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: "All notes"))
        var selected: NSMenuItem?
        for size in Settings.fontSizes {
            let item = NSMenuItem(title: "\(Int(size))px", action: #selector(pickSize(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = size
            item.state = size == Settings.fontSize ? .on : .off
            if item.state == .on { selected = item }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for (title, action, key) in [("Bigger", #selector(increaseFontSize(_:)), "+"), ("Smaller", #selector(decreaseFontSize(_:)), "-")] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
        }
        menu.popUp(positioning: selected, at: NSPoint(x: -14, y: button.bounds.height - 2), in: button)
    }

    @objc private func pickSize(_ sender: NSMenuItem) {
        if let size = sender.representedObject as? CGFloat { setFontSize(size) }
    }

    @objc func increaseFontSize(_ sender: Any?) {
        if let next = Settings.fontSizes.first(where: { $0 > Settings.fontSize }) { setFontSize(next) }
    }

    @objc func decreaseFontSize(_ sender: Any?) {
        if let prev = Settings.fontSizes.last(where: { $0 < Settings.fontSize }) { setFontSize(prev) }
    }

    func setFontSize(_ size: CGFloat) {
        Settings.fontSize = size
        fontChanged()
    }

    @objc func setFontSans(_ sender: Any?) { Settings.font = "sans"; fontChanged() }
    @objc func setFontSerif(_ sender: Any?) { Settings.font = "serif"; fontChanged() }
    @objc func setFontMono(_ sender: Any?) { Settings.font = "mono"; fontChanged() }
    @objc func setFontRounded(_ sender: Any?) { Settings.font = "rounded"; fontChanged() }
    @objc func setFontFamily(_ sender: Any?) {
        guard let family = (sender as? NSMenuItem)?.representedObject as? String else { return }
        Settings.font = "family:" + family
        fontChanged()
    }

    /// The font picker in the bottom bar: the four system faces (each shown in itself),
    /// Random, and every installed family in a submenu that's filled only when opened.
    @objc func showFontMenu(_ sender: Any?) {
        guard let button = sender as? NSView else { return }
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: "All notes"))
        let current = Settings.font
        let faces: [(String, String, Selector)] = [
            ("Sans", "sans", #selector(setFontSans(_:))), ("Serif", "serif", #selector(setFontSerif(_:))),
            ("Mono", "mono", #selector(setFontMono(_:))), ("Rounded", "rounded", #selector(setFontRounded(_:))),
        ]
        var selected: NSMenuItem?
        for (title, key, action) in faces {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.attributedTitle = NSAttributedString(string: title, attributes: [.font: Theme.font(for: key, size: 14)])
            item.state = current == key ? .on : .off
            if current == key { selected = item }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let random = NSMenuItem(title: "Random", action: #selector(setFontRandom(_:)), keyEquivalent: "")
        random.target = self
        menu.addItem(random)
        let other = NSMenuItem(title: "All Fonts", action: nil, keyEquivalent: "")
        let families = NSMenu(title: "All Fonts")
        families.delegate = fontFamiliesMenu
        other.submenu = families
        if let family = Theme.customFamily {
            other.title = "All Fonts (\(family))"
            other.state = .on
            selected = other
        }
        menu.addItem(other)
        menu.popUp(positioning: selected, at: NSPoint(x: -14, y: button.bounds.height - 2), in: button)
    }

    private let fontFamiliesMenu = FontFamiliesMenu()

    func setFont(_ value: String) { Settings.font = value; fontChanged() }

    /// Opens the sidebar on a goal (a reminder was clicked).
    func showGoal(_ meta: EntryMeta) {
        if sidebarItem.isCollapsed { toggleHistory(nil) }
        sidebar.showHabit(meta)
    }

    func showGoalsTab() {
        if sidebarItem.isCollapsed { toggleHistory(nil) }
        sidebar.selectTab(2)
    }

    var isSidebarShown: Bool { !sidebarItem.isCollapsed }

    func showJournalTab() {
        if sidebarItem.isCollapsed { toggleHistory(nil) }
        sidebar.selectTab(0)
    }

    /// The toolbar's + button (the tour points at it).
    var addButtonView: NSView? {
        Onboarding.find(in: window?.contentView?.superview) { v in
            guard let c = v as? NSControl, !v.isHiddenOrHasHiddenAncestor else { return false }
            return (c as? NSButton)?.image?.accessibilityDescription == "Add" || c.toolTip == "Add to this note"
        }
    }

    @objc func showSettings(_ sender: Any?) { SettingsWindowController.shared.show(main: self) }

    /// nil follows macOS.
    func setTheme(_ theme: String?) {
        Settings.theme = theme
        Theme.applyAppearance()
        editor.bar.refreshThemeIcon()
    }

    /// Everything drawn in the accent picks it up on the next redraw.
    func setAccent(_ id: String) {
        Settings.accent = id
        applyAccent()
    }

    func applyAccent() {
        editor.applyAccent()
        sidebar.applyAccent()
        for w in NSApp.windows { w.contentView?.setNeedsDisplayEverywhere() }
    }

    @objc func setFontRandom(_ sender: Any?) {
        let families = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }
        Settings.font = "family:" + (families.randomElement() ?? "Helvetica")
        fontChanged()
    }

    private func fontChanged() {
        // Words were selected: they may have meant just those. Fonts and sizes are for the whole page.
        if editor.textView.selectedRange().length > 0, window?.isKeyWindow == true {
            editor.flash("fonts and sizes are for the whole page. for one word: bold, italic, or a heading (⌘1–3)")
        }
        editor.applyFont()
        editor.bar.refreshFonts()
        AppModel.trimMemorySoon()
    }

    @objc func toggleTheme(_ sender: Any?) {
        Settings.theme = Theme.isDark ? "light" : "dark"
        Theme.applyAppearance()
        editor.bar.refreshThemeIcon()
    }

    @objc func toggleAutocorrect(_ sender: Any?) {
        Settings.autocorrect.toggle()
        editor.bar.refreshAutocorrect()
        editor.flash(Settings.autocorrect ? "Autocorrect on" : "Autocorrect off")
    }

    @objc func toggleTypewriter(_ sender: Any?) {
        Settings.typewriter.toggle()
        editor.textView.typewriterOwnsScroll = Settings.typewriter
        editor.updatePadding()
        if Settings.typewriter { editor.centerCaret(animated: true) }
    }

    @objc func toggleLiveMarkdown(_ sender: Any?) {
        Settings.liveMarkdown.toggle()
        editor.restyle()
    }

    @objc func toggleHideMarkup(_ sender: Any?) {
        Settings.hideMarkup.toggle()
        editor.restyle()
    }

    @objc func toggleTimer(_ sender: Any?) { editor.toggleTimer() }
    @objc func resetTimer(_ sender: Any?) { editor.resetTimer() }

    // MARK: Lock

    @objc func lockNow(_ sender: Any?) { if Settings.lockEnabled { lock.lock() } }

    @objc func toggleLockEnabled(_ sender: Any?) {
        Settings.lockEnabled.toggle()
    }

    @objc func setLockAfter(_ sender: NSMenuItem) { Settings.lockAfterMinutes = sender.tag }

    // MARK: URL scheme (Raycast etc.)

    /// unspool://today · unspool://new · unspool://open?name=… · unspool://quickopen · unspool://dump
    // MARK: Memories

    /// Photos, places, events and songs from the open entry's day.
    @objc func showMemories(_ sender: Any?) {
        #if UNSPOOL_HARNESS
        if ProcessInfo.processInfo.environment["UNSPOOL_CLIPS"] == "1" { return } // recording clips: nothing personal
        #endif
        guard let window, !isLocked else { return }
        closePanels()
        let day = editor.entry.front?.created ?? editor.entry.started
        let panel = MemoriesPanel(day: day)
        panel.onInsertText = { [weak self] text in
            self?.memories?.dismiss()
            self?.editor.insertLine(text)
        }
        panel.onInsertPlace = { [weak self] place in
            self?.memories?.dismiss()
            self?.editor.insertPlace(place)
        }
        panel.onInsertSong = { [weak self] song in
            self?.memories?.dismiss()
            self?.editor.insertSong(song)
        }
        panel.onInsertWeb = { [weak self] web in
            self?.memories?.dismiss()
            self?.editor.insertWeb(web)
        }
        panel.onInsertPhoto = { [weak self] asset in
            self?.memories?.dismiss()
            self?.editor.insertPhoto(asset)
        }
        panel.onClose = { [weak self] in
            self?.memories = nil
            AppModel.trimMemorySoon()
        }
        memories = panel
        panel.show(over: window)
    }

    // MARK: The + menu

    private func menuItem(_ title: String, _ symbol: String?, _ action: Selector?, _ key: String = "",
                          _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        item.target = self
        return item
    }

    /// What the toolbar's + adds to the note. (Size, font, timer and light/dark are in the bottom bar.)
    func makeAddMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(menuItem("Memories of This Day", "calendar", #selector(showMemories(_:)), "m", [.command, .shift]))
        m.addItem(menuItem("What's Playing", "music.note", #selector(insertNowPlaying(_:)), "p", [.command, .shift]))
        m.addItem(menuItem("Photo or File…", "photo", #selector(attachFile(_:)), "a", [.command, .shift]))
        m.addItem(menuItem(recorder.isRecording ? "Stop Recording" : "Record Audio", "mic", #selector(recordAudio(_:)), "r", [.command, .shift]))
        // Take Photo, Scan Documents, Add Sketch on a nearby iPhone or iPad. macOS only wires up the
        // File menu's item (at launch), so the + menu borrows that one while it's open.
        if let camera = CameraMenuItem.borrow() {
            camera.image = NSImage(systemSymbolName: "iphone", accessibilityDescription: nil)
            m.addItem(camera)
        }
        let mood = menuItem("Mood", "face.smiling", nil)
        let moods = NSMenu()
        // Health's seven steps, best first.
        for step in MoodScale.steps.reversed() {
            let item = menuItem(step.name, nil, #selector(insertMood(_:)))
            item.representedObject = step.name
            moods.addItem(item)
        }
        mood.submenu = moods
        m.addItem(mood)
        m.addItem(menuItem("Where I Am", "location", #selector(insertWhereIAm(_:))))
        return m
    }

    /// The menu under the note's name in the toolbar.
    private var datePopover: DatePopover?

    /// The title menu's Change Date…: the same popover as a click on the date line.
    @objc func changeDate(_ sender: Any?) {
        showDatePopover(below: chrome.titleView)
    }

    private func showDatePopover(below view: NSView) {
        datePopover?.popover.close()
        let popover = DatePopover(date: editor.date) { [weak self] date in
            self?.editor.changeDate(to: date)
            self?.datePopover = nil
        }
        datePopover = popover
        popover.show(below: view)
    }

    private(set) lazy var recorder = VoiceRecorder(host: self)

    @objc func recordAudio(_ sender: Any?) {
        #if UNSPOOL_HARNESS
        if ProcessInfo.processInfo.environment["UNSPOOL_CLIPS"] == "1" { return }
        #endif
        recorder.toggle()
    }

    // MARK: Print and export

    private var currentNote: (name: String, date: Date, body: String)? {
        guard let storage = editor.textView.textStorage else { return nil }
        return (editor.entry.name, editor.date, DocumentCodec.markdown(from: storage))
    }

    @objc func printNote(_ sender: Any?) {
        guard let note = currentNote else { return }
        Exporter.printNotes([note], vault: model.vault, in: window)
    }

    @objc func exportPDF(_ sender: Any?) {
        guard let note = currentNote, let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = note.name + ".pdf"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            if !Exporter.pdf([note], vault: self.model.vault, to: url) { NSSound.beep() } else { self.editor.flash("Exported") }
        }
    }

    @objc func exportMarkdown(_ sender: Any?) {
        guard let window, let storage = editor.textView.textStorage else { return }
        editor.saveNow()
        let name = editor.entry.name
        let text = editor.entry.url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? DocumentCodec.markdown(from: storage)
        let embeds = DocumentCodec.embeds(in: storage)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = name + ".md"
        panel.message = embeds.isEmpty ? "" : "Its \(embeds.count) attachment\(embeds.count == 1 ? "" : "s") go in an attachments folder beside it."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do { try Exporter.markdown(name: name, text: text, embeds: embeds, vault: self.model.vault, to: url); self.editor.flash("Exported") }
            catch { NSSound.beep() }
        }
    }

    /// Every journal note between two dates, oldest first, in one PDF.
    @objc func exportJournal(_ sender: Any?) {
        guard let window else { return }
        editor.saveNow()
        let range = DateRangeAccessory()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "Journal.pdf"
        panel.accessoryView = range
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            let cal = Calendar.current
            let start = cal.startOfDay(for: min(range.from.dateValue, range.to.dateValue))
            let end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: max(range.from.dateValue, range.to.dateValue)))!
            let notes = self.model.vault.entries
                .filter { $0.kind == .journal && $0.created >= start && $0.created < end }
                .sorted { $0.created < $1.created }
                .compactMap { m -> (name: String, date: Date, body: String)? in
                    guard let text = try? String(contentsOf: m.url, encoding: .utf8) else { return nil }
                    return (m.name, m.created, FrontmatterCodec.split(text).1)
                }
            guard !notes.isEmpty else { self.editor.flash("No notes in those days"); return }
            if !Exporter.pdf(notes, vault: self.model.vault, to: url) { NSSound.beep() } else {
                self.editor.flash("Exported \(notes.count) note\(notes.count == 1 ? "" : "s")")
            }
        }
    }

    @objc func showCalendar(_ sender: Any?) { LookBackWindows.shared.showCalendar(host: self) }
    @objc func showMap(_ sender: Any?) { LookBackWindows.shared.showMap(host: self) }
    @objc func showAttachments(_ sender: Any?) { LookBackWindows.shared.showAttachments(host: self) }

    @objc func togglePin(_ sender: Any?) {
        editor.setPinned(!editor.isPinned)
        sidebar.reload()
    }

    /// The sidebar's Pin to Top / Unpin, for any note (the open one goes through the editor so its
    /// next save keeps the pin).
    func setPinned(_ pinned: Bool, meta: EntryMeta) {
        if editor.entry.url == meta.url {
            editor.setPinned(pinned)
        } else {
            do { try model.vault.setPinned(pinned, at: meta.url) } catch { NSSound.beep() }
            model.indexDidChange()
        }
        sidebar.reload()
    }

    func makeTitleMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(menuItem("Rename…", "pencil", #selector(renameCurrent(_:)), "r"))
        m.addItem(menuItem("Change Date…", "calendar", #selector(changeDate(_:)), ""))
        m.addItem(menuItem(editor.isPinned ? "Unpin" : "Pin to Top", editor.isPinned ? "pin.slash" : "pin", #selector(togglePin(_:)), ""))
        m.addItem(menuItem("Show in Finder", "folder", #selector(revealInFinder(_:)), "r", [.command, .option]))
        m.addItem(.separator())
        m.addItem(menuItem("Move to Trash", "trash", #selector(moveToTrash(_:)), "\u{8}"))
        return m
    }

    /// The mood goes in as a #mood tag, like on the iPhone, and waits in the journal folder for the
    /// iPhone to put it in Health (a Mac can't) at the time it was picked.
    @objc func insertMood(_ sender: Any?) {
        guard let name = (sender as? NSMenuItem)?.representedObject as? String,
              let step = MoodScale.steps.first(where: { $0.name == name }) else { return }
        editor.insertLine(MoodScale.tag(name))
        // Only the iPhone app's own folder has an iPhone to pick the mood up.
        guard WelcomeWindowController.isAppContainer(model.vault.root) else { return }
        do {
            try MoodQueue.add(PendingMood(valence: step.valence), in: MoodQueue.folder(in: model.vault))
            editor.flash("Your iPhone will add this mood to Health")
        } catch {
            editor.flash("Couldn't save the mood for Health")
        }
    }

    @objc func insertWhereIAm(_ sender: Any?) {
        #if UNSPOOL_HARNESS
        if ProcessInfo.processInfo.environment["UNSPOOL_CLIPS"] == "1" { return } // recording clips: nothing personal
        #endif
        editor.flash("Finding where you are…")
        WhereIAm.find { [weak self] place, problem in
            guard let self else { return }
            if let place { self.editor.insertPlace(place) } else { self.editor.flash(problem ?? "Couldn't find where you are") }
        }
    }

    /// Whatever is playing on this Mac (Spotify, Music, a video in the browser…), as a card at the caret.
    @objc func insertNowPlaying(_ sender: Any?) {
        #if UNSPOOL_HARNESS
        if ProcessInfo.processInfo.environment["UNSPOOL_CLIPS"] == "1" { return } // recording clips: nothing personal
        #endif
        NowPlaying.resolve { [weak self] result in
            guard let self else { return }
            switch result {
            case .song(let song): self.editor.insertSong(song)
            case .web(let web): self.editor.insertWeb(web)
            case .text(let line): self.editor.insertLine(line)
            case .nothing: self.editor.flash("Nothing is playing")
            }
        }
    }

    func handle(url: URL) {
        showWindow(nil)
        NSApp.activateUnlessQuiet()
        guard !isLocked else { return }
        let command = (url.host ?? url.path).trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        switch command {
        case "new":
            if let prompt = query?.first(where: { $0.name == "prompt" })?.value, !prompt.isEmpty {
                editor.newEntry(prompt: prompt)
            } else {
                editor.newEntry()
            }
        case "open":
            if let name = query?.first(where: { $0.name == "name" })?.value { editor.openLink(name) }
        case "quickopen", "search": quickOpen(nil)
        case "dump": quickDump(nil)
        case "memories": showMemories(nil)
        default: editor.openToday()
        }
    }
}

/// Continuity Camera when the editor isn't focused (say the sidebar list has focus and the + menu
/// is opened): the window controller is still in the responder chain, so it takes the photo or
/// scan and puts it where the note's caret was.
extension MainWindowController: @preconcurrency NSServicesMenuRequestor {
    private static let cameraTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, .pdf, .init("public.jpeg"), .init("public.heic")]

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        if let returnType, Self.cameraTypes.contains(returnType) { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func readSelection(from pboard: NSPasteboard) -> Bool {
        guard pboard.availableType(from: Self.cameraTypes) != nil else { return false }
        return editor.importPasteboard(pboard, at: editor.textView.selectedRange().location)
    }
}


/// The File menu's "Insert from iPhone or iPad", which macOS fills with nearby devices. A menu item
/// lives in one menu at a time: `borrow` takes it out for the + menu, `giveBack` returns it.
@MainActor
enum CameraMenuItem {
    private static weak var home: NSMenu?
    private static var index = 0
    /// Strong: while borrowed, the + menu clearing its items must not free it.
    private static var borrowed: NSMenuItem?

    private static func find(_ menu: NSMenu?) -> NSMenuItem? {
        for i in menu?.items ?? [] {
            if i.identifier == NSMenuItem.importFromDeviceIdentifier { return i }
            if let found = find(i.submenu) { return found }
        }
        return nil
    }

    static func borrow() -> NSMenuItem? {
        giveBack()
        guard let found = find(NSApp.mainMenu), let menu = found.menu else { return nil }
        home = menu
        index = menu.index(of: found)
        borrowed = found
        menu.removeItem(found)
        found.title = "From iPhone or iPad"
        return found
    }

    static func giveBack() {
        guard let found = borrowed else { return }
        borrowed = nil
        found.menu?.removeItem(found)
        found.image = nil
        found.title = "Insert from iPhone or iPad"
        if let home { home.insertItem(found, at: min(index, home.numberOfItems)) }
    }

    /// The menu bar asks macOS's device controller to list nearby iPhones and iPads when a menu
    /// opens; a pop-up menu doesn't, so the + menu asks it the same way (if this macOS still has it).
    /// Asking at launch and on coming to the front also starts the search, so the list is ready.
    static func fill(_ menu: NSMenu? = nil) {
        guard let item = borrowed ?? find(NSApp.mainMenu), let controller = item.target as? NSObject,
              let target = menu ?? item.menu else { return }
        let sel = NSSelectorFromString("updateMenu:withEvent:withFlags:")
        guard controller.responds(to: sel), let imp = controller.method(for: sel) else { return }
        typealias Update = @convention(c) (AnyObject, Selector, NSMenu, NSEvent?, Int) -> Void
        unsafeBitCast(imp, to: Update.self)(controller, sel, target, NSApp.currentEvent, 0)
    }

    static func retitle() {
        find(NSApp.mainMenu)?.title = "Insert from iPhone or iPad"
    }
}

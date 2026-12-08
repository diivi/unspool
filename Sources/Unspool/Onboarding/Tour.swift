import AppKit
import UnspoolCore

/// The hands-on tour: a card points at one thing at a time, says what to try, and ticks itself
/// off when you've done it in your own journal. Pause any time (Help › Continue the Tour picks it up),
/// jump to any chapter, and at the end bin whatever was made during it.
@MainActor
final class Tour: NSObject, NSMenuDelegate {
    static let shared = Tour()

    enum Anchor {
        case caret, title, add, newGoal, chart, search
        /// The note made from a [[link]], in the sidebar's list.
        case linkedNote
        /// The middle of the writing area: for things with no button of their own, like ⌘K.
        case center
        /// Which side of the thing the card sits on: below the caret, title and +, left of the sidebar bits.
        var side: Side { switch self { case .caret, .title, .add: .below; case .newGoal, .chart, .search, .linkedNote: .left; case .center: .center } }
    }
    enum Side { case below, left, center }

    struct Chapter {
        let id: String
        let name: String
        let title: String
        var body: String
        /// What to try; nil shows a "got it" button instead.
        let task: String?
        var anchor: Anchor
        /// For a `.linkedNote` chapter when the links chapter made no note (so the tour made one): what to say.
        var bodyWithoutNote: String?
        /// The clip's height over its width.
        var aspect: CGFloat = 9.0 / 16
        var setup: (MainWindowController) -> Void = { _ in }
        var done: ((MainWindowController) -> Bool)?
    }

    private weak var main: MainWindowController?
    private var panel: TourPanel?
    private var spotlight: Spotlight?
    /// The note linked in the links chapter, opened for the paste chapter.
    private var linked: String?
    private var panelAnchor: Anchor = .caret
    private var card: TourCard?
    private var observers: [NSObjectProtocol] = []
    private(set) var isRunning = false
    private var index = 0
    private var ticking = false
    private var known: Set<URL> = []
    private var lastCaretY: CGFloat = -1

    func attach(_ main: MainWindowController) { self.main = main }

    // MARK: Chapters

    let chapters: [Chapter] = [
        Chapter(id: "write", name: "Just write", title: "just write",
                body: "no save button, no setup. type and it's saved. the note's named after today until you give it a name.",
                task: "type a sentence. anything. what you had for lunch counts.", anchor: .caret,
                setup: { main in
                    if !main.isOnBlankNewNote, Tour.wordCount(main) > 0 { main.editor.newEntry() }
                },
                done: { main in main.editor.entry.kind == .journal && Tour.wordCount(main) >= 4 }),
        Chapter(id: "name", name: "Naming", title: "give it a name (or don't)",
                body: "press ⌘R, or click the name up here and pick Rename. or keep the date, honestly it's a good name.",
                task: "rename this note", anchor: .title,
                done: { main in main.editor.entry.url != nil && !Vault.isDefaultName(main.editor.entry.name) }),
        Chapter(id: "tags", name: "#tags", title: "#tags, anywhere",
                body: "drop a #tag in any sentence. every note with it is one click away, right from the tag or the sidebar.",
                task: "type a #tag, like #lunch", anchor: .caret,
                done: { main in Tour.matches(main, #"(^|[\s(])#[\p{L}\p{N}_][\p{L}\p{N}_/-]*"#) }),
        Chapter(id: "people", name: "People", title: "@ your people",
                body: "type @ and a name, then Return. someone new gets their own page that collects everything you write about them.",
                task: "type @ and a name, then Return", anchor: .caret,
                done: { main in Tour.mentionsPerson(main) }),
        Chapter(id: "links", name: "Links", title: "link notes together",
                body: "type [[ and a name. no note by that name yet? pick “New note” and it's made. ⌘-click a link to jump there.",
                task: "type [[ and pick or make a note", anchor: .caret,
                done: { main in Tour.linksNote(main) }),
        Chapter(id: "search", name: "Search", title: "find anything",
                body: "see? your new note's already in the sidebar. and ⌘K finds any note by its name, a #tag or a word inside it.",
                task: "press ⌘K", anchor: .linkedNote,
                bodyWithoutNote: "here's a new note to try things in: “Ideas”, in the sidebar. and ⌘K finds any note by its name, a #tag or a word inside it.",
                setup: { main in main.showJournalTab() },
                done: { _ in NSApp.windows.contains { $0 is PickerPanel && $0.isVisible } }),
        Chapter(id: "paste", name: "Paste a link", title: "paste a link, get a card",
                body: "here's that new note. paste a YouTube video, a song, an article or a place on an empty line: it turns into a card by itself.",
                task: "paste any link on an empty line", anchor: .caret,
                setup: { main in Tour.openLinkedNote(main) },
                done: { main in
                    // Cards are attachments in the editor; written out they're "🔗 [..](..)", "▶️ …" or "🎵 …".
                    DocumentCodec.markdown(from: main.editor.textView.textStorage!)
                        .range(of: #"(?m)^(🔗|▶️|🎵) \["#, options: .regularExpression) != nil
                }),
        Chapter(id: "memories", name: "Memories", title: "+ adds the good stuff",
                body: "the song that's playing, photos and places from that day, your mood. it all sits right in the note.",
                task: "add something from +", anchor: .add,
                // Cards already in the note (the paste chapter leaves one) don't count: only a new one.
                setup: { main in Tour.cardsAtStart = Tour.cardCount(main) },
                done: { main in
                    Tour.cardCount(main) > Tour.cardsAtStart
                        || NSApp.windows.contains { $0 is MemoriesPanel && $0.isVisible }
                }),
        Chapter(id: "goals", name: "Goals", title: "goals that track themselves",
                body: "a goal is just a tag. “Gym 3 a week” counts every note with #gym, and keeps your streak.",
                task: "click New Goal, try “Read 12 books this year”", anchor: .newGoal,
                setup: { main in main.showGoalsTab() },
                done: { main in Tour.madeGoal(main) }),
        Chapter(id: "chart", name: "Your year", title: "your year, in squares",
                body: "every day you write fills a square, darker the more you wrote. click one to see that day. the name above switches it to moods or a goal.",
                task: nil, anchor: .chart, aspect: 298.0 / 640,
                setup: { main in main.showJournalTab() }),
        Chapter(id: "format", name: "Formatting", title: "make it look nice",
                body: "select some words and a little bar pops up: bold, headings, lists, checkboxes. the markdown symbols hide when you're not on that line.",
                task: "select a few words", anchor: .caret,
                setup: { main in
                    // Nothing to select (the writing chapters were skipped): a line to play with.
                    if wordCount(main) < 3 {
                        let tv = main.editor.textView!
                        let end = (tv.string as NSString).length
                        tv.setSelectedRange(NSRange(location: end, length: 0))
                        // On its own line: never glued onto a #mood tag or a card that's already there.
                        let lead = end == 0 || tv.string.hasSuffix("\n") ? "" : "\n"
                        tv.insertText(lead + "make this line bold, or a heading, or a checkbox", replacementRange: tv.selectedRange())
                    }
                },
                done: { main in main.editor.formatBar.map { !$0.isHidden } ?? false || Tour.matches(main, #"\*\*[^*\n]+\*\*|(?m)^#{1,3} |^- \[ \]"#) }),
        Chapter(id: "settings", name: "Settings", title: "make it yours",
                body: "fonts, the #tag color, reminders, a Touch ID lock. all of it's in Settings.",
                task: "press ⌘, (command comma)", anchor: .center, aspect: 308.0 / 520,
                done: { _ in SettingsWindowController.shared.window?.isVisible == true }),
    ]

    private static func text(_ main: MainWindowController) -> String { main.editor.textView.string }
    private static func wordCount(_ main: MainWindowController) -> Int {
        text(main).split(whereSeparator: { $0.isWhitespace }).count
    }
    /// Cards in the note when the + chapter opened.
    static var cardsAtStart = 0
    /// In the editor a song, video, link, place or photo is a card (an attachment character); it only
    /// becomes "🎵 [..](..)" text on disk. A mood is a #mood/ tag.
    static func cardCount(_ main: MainWindowController) -> Int {
        let pattern = #"\x{FFFC}|(?m)^(🎵|📍|▶️|🔗|!\[\[)|#mood/"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return 0 }
        let t = text(main)
        return re.numberOfMatches(in: t, range: NSRange(t.startIndex..., in: t))
    }

    private static func matches(_ main: MainWindowController, _ pattern: String) -> Bool {
        text(main).range(of: pattern, options: .regularExpression) != nil
    }
    /// A [[link]] to a note, not a person (the people chapter, just before, leaves one of those behind).
    /// Remembers which, so the next chapter can open it.
    private static func linksNote(_ main: MainWindowController) -> Bool {
        let s = text(main)
        guard let re = try? NSRegularExpression(pattern: #"\[\[([^\]|\n]+)(\|[^\]\n]*)?\]\]"#) else { return false }
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let r = Range(m.range(at: 1), in: s) else { continue }
            let name = String(s[r])
            if main.model.vault.entry(named: name)?.kind != .person { shared.linked = name; return true }
        }
        return false
    }

    /// Opens the note made from a [[link]] in the last chapter (only one the tour made), ready for a paste
    /// on an empty line at the end; otherwise a fresh note.
    private static func openLinkedNote(_ main: MainWindowController) {
        let vault = main.model.vault
        if let name = shared.linked, let meta = vault.entry(named: name), meta.kind == .journal,
           let started = Settings.tourStarted, meta.created >= started.addingTimeInterval(-1) {
            main.editor.open(meta)
            let tv = main.editor.textView!
            let end = (tv.string as NSString).length
            tv.setSelectedRange(NSRange(location: end, length: 0))
            if end > 0, !tv.string.hasSuffix("\n") { tv.insertText("\n", replacementRange: tv.selectedRange()) }
            return
        }
        if !main.isOnBlankNewNote, wordCount(main) > 0 || matches(main, #"\x{FFFC}"#) { main.editor.newEntry() }
    }
    private static func mentionsPerson(_ main: MainWindowController) -> Bool {
        let s = text(main)
        guard let re = try? NSRegularExpression(pattern: #"\[\[([^\]|\n]+)"#) else { return false }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).contains { m in
            guard let r = Range(m.range(at: 1), in: s) else { return false }
            return main.model.vault.entry(named: String(s[r]))?.kind == .person
        }
    }
    private static func madeGoal(_ main: MainWindowController) -> Bool {
        guard let started = Settings.tourStarted else { return false }
        return main.model.vault.entries.contains { $0.kind == .habit && $0.created >= started.addingTimeInterval(-1) }
    }

    // MARK: Running

    var hasProgress: Bool { Settings.tourStep != nil }

    /// Starts at `chapter`, or where it was left (the first one when it's new).
    func start(at chapter: Int? = nil) {
        guard let main else { return }
        main.showWindow(nil)
        NSApp.activateUnlessQuiet()
        if Settings.tourStarted == nil || Settings.tourStep == nil && chapter == nil {
            Settings.tourStarted = Date()
            Settings.tourDone = []
            Settings.tourMade = []
        }
        index = max(0, min(chapters.count - 1, chapter ?? Settings.tourStep ?? 0))
        Settings.tourStep = index
        known = Set(main.model.vault.entries.map(\.url))
        if !isRunning {
            isRunning = true
            observe(main)
        }
        showChapter()
    }

    func pause() {
        guard isRunning else { return }
        stopRunning()
        main?.editor.flash("tour paused · Help › Continue the Tour picks it back up")
    }

    private func stopRunning() {
        isRunning = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        panel?.dismiss()
        panel = nil
        spotlight?.dismiss()
        spotlight = nil
    }

    private func observe(_ main: MainWindowController) {
        let nc = NotificationCenter.default
        let check: (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        observers = [
            nc.addObserver(forName: NSText.didChangeNotification, object: main.editor.textView, queue: .main) { [weak self] n in
                check(n)
                MainActor.assumeIsolated { self?.followCaret() }
            },
            nc.addObserver(forName: NSTextView.didChangeSelectionNotification, object: main.editor.textView, queue: .main) { [weak self] _ in
                // The format bar shows after the mouse comes up.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { MainActor.assumeIsolated { self?.check() } }
            },
            nc.addObserver(forName: AppModel.indexChanged, object: nil, queue: .main) { [weak self] n in
                MainActor.assumeIsolated { self?.recordMade() }
                check(n)
            },
            nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main, using: check),
            // A resized window would leave the spotlight's cutout in the wrong place.
            nc.addObserver(forName: NSWindow.didResizeNotification, object: main.window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.spotlight?.dismiss(); self?.spotlight = nil }
            },
            nc.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { [weak self] _ in
                // Panels (Memories, ⌘K) show without becoming key in some paths.
                MainActor.assumeIsolated { if self?.chapters[self?.index ?? 0].anchor == .add || self?.chapters[self?.index ?? 0].anchor == .search { self?.check() } }
            },
        ]
    }

    /// Notes, people and goals that appear while the tour runs are the tour's.
    private func recordMade() {
        guard let main, let started = Settings.tourStarted else { return }
        var made = Settings.tourMade
        for e in main.model.vault.entries where !known.contains(e.url) {
            known.insert(e.url)
            guard e.created >= started.addingTimeInterval(-1) else { continue }
            let t = e.created.timeIntervalSince1970.rounded()
            if !made.contains(t) { made.append(t) }
        }
        Settings.tourMade = made
    }

    private func check() {
        guard isRunning, !ticking, let main, index < chapters.count, let done = chapters[index].done else { return }
        if done(main) { complete() }
    }

    /// Ticks the task off and offers "next": the card stays put until it's clicked, so it never jumps
    /// while you're still mid-sentence. `ticking` keeps it from ticking twice.
    private func complete() {
        ticking = true
        var d = Settings.tourDone
        d.insert(chapters[index].id)
        Settings.tourDone = d
        card?.showDone()
    }

    private func advance() {
        if index + 1 < chapters.count {
            index += 1
            Settings.tourStep = index
            showChapter()
        } else {
            showFinish()
        }
    }

    @objc private func skip() { advance() }
    @objc private func gotIt() {
        var d = Settings.tourDone
        d.insert(chapters[index].id)
        Settings.tourDone = d
        advance()
    }
    @objc private func pauseClicked() { pause() }

    private func showChapter() {
        guard let main else { return }
        ticking = false
        var chapter = chapters[index]
        // Writing chapters happen in a journal note, never on a goal's or a person's page
        // (bolding "goal:" there would break the goal).
        if chapter.anchor == .caret || chapter.anchor == .title, main.editor.entry.kind != .journal {
            main.showJournalTab()
            main.editor.openToday()
        }
        chapter.setup(main)
        // Nothing new from the links chapter to light up (skipped, or it linked a person): don't say "see?".
        // The links chapter made no note (skipped, or it linked a person): make one, so there's always
        // a note to point at here and to paste into next. (Ask the notes, not the sidebar's rows: the
        // sidebar may only just be opening.)
        if chapter.anchor == .linkedNote, linked.flatMap({ main.model.vault.entry(named: $0) })?.kind != .journal {
            var name = "Ideas", n = 2
            while let e = main.model.vault.entry(named: name), e.kind != .journal { name = "Ideas \(n)"; n += 1 }
            if let made = main.createNote(named: name) {
                linked = made.name
                if let alt = chapter.bodyWithoutNote { chapter.body = alt }
            } else {
                chapter.anchor = .center
            }
        }
        let card = TourCard(chapter: chapter, number: index + 1, of: chapters.count,
                            done: Settings.tourDone.contains(chapter.id))
        card.onSkip = { [weak self] in self?.skip() }
        card.onPause = { [weak self] in self?.pause() }
        card.onGotIt = { [weak self] in self?.gotIt() }
        card.chapterMenu = { [weak self] in self?.chaptersMenu() ?? NSMenu() }
        if chapter.anchor == .linkedNote {
            // The sidebar slides open in setup: point at the row once it's there.
            let anchor = chapter.anchor, number = index
            panel?.dismiss(); panel = nil
            spotlight?.dismiss(); spotlight = nil
            self.card = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isRunning, self.index == number, self.card == nil else { return }
                    self.present(card, at: anchor)
                }
            }
        } else {
            present(card, at: chapter.anchor)
        }
        if chapter.anchor == .caret || chapter.anchor == .title {
            main.window?.makeFirstResponder(main.editor.textView)
        }
        // Already done (e.g. the note already has a #tag): tick it off after a beat.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in MainActor.assumeIsolated { self?.check() } }
    }

    private func present(_ card: TourCard, at anchor: Anchor) {
        guard let main, let window = main.window else { return }
        panel?.dismiss()
        spotlight?.dismiss()
        spotlight = nil
        self.card = card
        let p = TourPanel(card)
        panel = p
        panelAnchor = anchor
        // Let the window lay out (sidebar opening, tab switching) before measuring.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.panel === p else { return }
                let target = self.anchorRect(anchor, main)
                p.show(over: window, at: target, side: anchor.side)
                // No arrow on the card, so everything but the thing itself dims a little (not for the caret: that's where you type).
                if anchor != .caret, anchor != .center, card.isChapter {
                    let r = Spotlight()
                    r.show(around: target, over: window, below: p)
                    self.spotlight = r
                }
                // The card never takes the keyboard: typing stays in the note.
                window.makeKey()
                if anchor == .caret || anchor == .title { window.makeFirstResponder(main.editor.textView) }
            }
        }
    }

    /// The anchor, in screen coordinates.
    private func anchorRect(_ anchor: Anchor, _ main: MainWindowController) -> NSRect {
        let (view, rect, _) = position(anchor, main)
        guard let w = view.window else { return .zero }
        return w.convertToScreen(view.convert(rect, to: nil))
    }

    private func position(_ anchor: Anchor, _ main: MainWindowController) -> (NSView, NSRect, NSRectEdge) {
        let tv = main.editor.textView!
        switch anchor {
        case .title:
            let v = main.chrome.titleView
            return (v, v.bounds, .minY)
        case .add:
            if let v = main.addButtonView { return (v, v.bounds, .minY) }
        case .newGoal, .chart, .search:
            let a = main.sidebar.tourAnchors
            let v = anchor == .newGoal ? a.newGoal : anchor == .chart ? a.chart : a.search
            if v.window != nil, !v.isHiddenOrHasHiddenAncestor, v.bounds.width > 0 { return (v, v.bounds, .minX) }
        case .caret: break
        case .center:
            let v = main.editor.view
            return (v, v.bounds, .minY)
        case .linkedNote:
            // The row spans the sidebar edge to edge; its rounded highlight is inset 8 × 2. Ring that,
            // not the row (the ring's own margin would run off the window).
            if let name = linked, let v = main.sidebar.rowView(forNote: name) { return (v, v.bounds.insetBy(dx: 12, dy: 6), .minX) }
            let v = main.sidebar.tourAnchors.search
            return (v, v.bounds, .minX)
        }
        lastCaretY = caretRect(tv).minY
        return (tv, caretRect(tv), tv.isFlipped ? .maxY : .minY)
    }

    private func caretRect(_ tv: NSTextView) -> NSRect {
        let loc = min(tv.selectedRange().location, (tv.string as NSString).length)
        guard let window = tv.window else { return NSRect(x: 0, y: 0, width: 2, height: 20) }
        let screen = tv.firstRect(forCharacterRange: NSRange(location: loc, length: 0), actualRange: nil)
        var r = tv.convert(window.convertFromScreen(screen), from: nil)
        if r.height < 4 { r.size.height = 20 }
        r.size.width = 2
        // Keep it inside the visible text, so the card never hangs off-screen.
        let visible = tv.visibleRect.insetBy(dx: 0, dy: 40)
        r.origin.y = min(max(r.origin.y, visible.minY), visible.maxY - r.height)
        return r
    }

    /// The card follows the caret down the page, a line at a time.
    private func followCaret() {
        guard isRunning, let p = panel, let main, panelAnchor == .caret, let tv = main.editor.textView, let window = main.window else { return }
        let r = caretRect(tv)
        lastCaretY = r.minY
        // Suggestion lists (@, [[, #) open right under the caret too: the card steps around them.
        let lists = window.childWindows?.filter { $0 !== p && $0.isVisible }.map(\.frame) ?? []
        p.show(over: window, at: window.convertToScreen(tv.convert(r, to: nil)), side: .below, avoiding: lists, animated: false)
    }

    #if UNSPOOL_HARNESS
    var cardWindow: NSWindow? { panel }
    func debugFinish() { showFinish() }
    func debugEnd(delete: Bool) { finish(delete: delete) }
    #endif

    // MARK: The end

    private func showFinish() {
        guard let main else { return }
        recordMade()
        let made = madeEntries(main)
        let card = TourCard.finish(made: made.map(\.name))
        card.onDelete = { [weak self] in self?.finish(delete: true) }
        card.onKeep = { [weak self] in self?.finish(delete: false) }
        present(card, at: .center)
    }

    private func madeEntries(_ main: MainWindowController) -> [EntryMeta] {
        let made = Set(Settings.tourMade)
        guard let started = Settings.tourStarted else { return [] }
        return main.model.vault.entries.filter { e in
            e.created >= started.addingTimeInterval(-1) && made.contains(e.created.timeIntervalSince1970.rounded())
        }
        .sorted { $0.created < $1.created }
    }

    private func finish(delete: Bool) {
        guard let main else { return }
        let started = Settings.tourStarted
        if delete {
            main.editor.saveNow()
            let made = madeEntries(main)
            for meta in made { main.trash(meta) }
            // Pictures and files added during the tour that nothing uses now.
            if let started {
                let fm = FileManager.default
                for url in main.model.vault.unusedAttachments() {
                    let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                    if created >= started { try? fm.trashItem(at: url, resultingItemURL: nil) }
                }
            }
            main.model.indexDidChange()
            if !made.isEmpty { main.editor.flash("binned \(made.count) · they're in the Trash if you change your mind") }
        }
        stopRunning()
        Settings.tourStep = nil
        Settings.tourMade = []
        Settings.tourStarted = nil
        if delete { main.editor.openToday() }
    }

    // MARK: Help menu

    /// Help › Welcome, Take/Continue the Tour, its chapters.
    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items where item.tag == 7070 { menu.removeItem(item) }
        func add(_ item: NSMenuItem) { item.tag = 7070; menu.addItem(item) }
        let welcome = NSMenuItem(title: "Welcome to \(Settings.appName)…", action: #selector(AppDelegate.showWelcome(_:)), keyEquivalent: "")
        add(welcome)
        add(.separator())
        let next = Settings.tourStep.map { "Continue the Tour (\(chapters[min($0, chapters.count - 1)].name))" } ?? "Take the Tour"
        let go = NSMenuItem(title: isRunning ? "Pause the Tour" : next, action: #selector(toggleFromMenu(_:)), keyEquivalent: "")
        go.target = self
        add(go)
        let chaptersItem = NSMenuItem(title: "Tour Chapters", action: nil, keyEquivalent: "")
        chaptersItem.submenu = chaptersMenu()
        add(chaptersItem)
        if hasProgress {
            let restart = NSMenuItem(title: "Start the Tour Over", action: #selector(restart(_:)), keyEquivalent: "")
            restart.target = self
            add(restart)
        }
    }

    func chaptersMenu() -> NSMenu {
        let m = NSMenu()
        let done = Settings.tourDone
        for (n, c) in chapters.enumerated() {
            let item = NSMenuItem(title: "\(n + 1). \(c.name)", action: #selector(jump(_:)), keyEquivalent: "")
            item.target = self
            item.tag = n
            item.state = done.contains(c.id) ? .on : .off
            m.addItem(item)
        }
        return m
    }

    @objc private func toggleFromMenu(_ sender: Any?) { isRunning ? pause() : start() }
    @objc private func jump(_ sender: NSMenuItem) { start(at: sender.tag) }
    @objc private func restart(_ sender: Any?) {
        stopRunning()
        Settings.tourStep = nil
        start(at: 0)
    }
}

/// The card: a clip, the chapter, what to try (ticks when done), and skip / pause.
@MainActor
final class TourCard: NSViewController {
    var onSkip: () -> Void = {}
    var onPause: () -> Void = {}
    var onGotIt: () -> Void = {}
    var onDelete: () -> Void = {}
    var onKeep: () -> Void = {}
    var chapterMenu: () -> NSMenu = { NSMenu() }

    private var chapter: Tour.Chapter?
    var isChapter: Bool { chapter != nil }
    private var number = 0, total = 0, alreadyDone = false
    private var made: [String] = []
    private let taskIcon = Onboarding.symbol("circle", size: 15, weight: .medium, color: Theme.tertiary)
    private var taskLabel: NSTextField?
    private var footer: NSStackView?
    private var skipButton: NSView?

    static let width: CGFloat = 340

    convenience init(chapter: Tour.Chapter, number: Int, of total: Int, done: Bool) {
        self.init(nibName: nil, bundle: nil)
        self.chapter = chapter
        self.number = number
        self.total = total
        self.alreadyDone = done
    }

    static func finish(made: [String]) -> TourCard {
        let c = TourCard(nibName: nil, bundle: nil)
        c.made = made
        return c
    }

    override func loadView() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 12, right: 14)
        let inner = Self.width - 28
        if let chapter { build(chapter, stack, inner) } else { buildFinish(stack, inner) }
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        view = stack
    }

    private func build(_ c: Tour.Chapter, _ stack: NSStackView, _ inner: CGFloat) {
        let clip = ClipView(c.id, radius: 9)
        clip.translatesAutoresizingMaskIntoConstraints = false
        clip.widthAnchor.constraint(equalToConstant: inner).isActive = true
        clip.heightAnchor.constraint(equalToConstant: (inner * c.aspect).rounded()).isActive = true
        stack.addArrangedSubview(clip)
        stack.setCustomSpacing(12, after: clip)

        let step = BarButton("\(number) of \(total)", trailingSymbol: "chevron.down", target: self, action: #selector(showChapters(_:)))
        step.fontSize = 11.5
        step.toolTip = "Jump to any chapter"
        stack.addArrangedSubview(step)
        stack.setCustomSpacing(2, after: step)

        let title = Onboarding.headline(c.title, size: 21)
        title.alignment = .left
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(Onboarding.body(c.body, size: 13, width: inner, align: .left))

        if let task = c.task {
            let label = NSTextField(wrappingLabelWithString: task)
            label.isSelectable = false
            label.font = .systemFont(ofSize: 13, weight: .medium)
            label.textColor = Theme.text
            label.preferredMaxLayoutWidth = inner - 26
            taskLabel = label
            let row = NSStackView(views: [taskIcon, label])
            row.spacing = 7
            row.alignment = .firstBaseline
            stack.setCustomSpacing(12, after: stack.arrangedSubviews.last!)
            stack.addArrangedSubview(row)
        }

        let pause = PillButton("pause", .plain, target: self, action: #selector(pauseClicked))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        var buttons: [NSView] = [pause, spacer]
        if c.task == nil {
            buttons.append(PillButton("got it", .primary, target: self, action: #selector(gotItClicked)))
        } else {
            let b = alreadyDone ? PillButton("next", .primary, target: self, action: #selector(skipClicked))
                                : PillButton(number == 2 ? "keep the date" : "skip", .plain, target: self, action: #selector(skipClicked))
            skipButton = b
            buttons.append(b)
        }
        let footer = NSStackView(views: buttons)
        self.footer = footer
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.widthAnchor.constraint(equalToConstant: inner).isActive = true
        // As tall as the big "next" button from the start, so skip → next doesn't make the card jump.
        footer.heightAnchor.constraint(equalToConstant: 40).isActive = true
        stack.setCustomSpacing(12, after: stack.arrangedSubviews.last!)
        stack.addArrangedSubview(footer)
        if alreadyDone { markDone() }
    }

    private func buildFinish(_ stack: NSStackView, _ inner: CGFloat) {
        let party = Onboarding.symbol("party.popper", size: 30, weight: .light)
        stack.addArrangedSubview(party)
        let title = Onboarding.headline("that's the tour.", size: 22)
        title.alignment = .left
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(Onboarding.body("you know basically everything now. go write something real.",
                                                 size: 13, width: inner, align: .left))
        let row: NSStackView
        if made.isEmpty {
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            row = NSStackView(views: [spacer, PillButton("done", .primary, target: self, action: #selector(keepClicked))])
        } else {
            let names = made.prefix(2).map { "“\($0)”" }.joined(separator: made.count == 2 ? " and " : ", ")
            let more = made.count > 2 ? " and \(made.count - 2) more" : ""
            let what = made.count == 1 ? "you made \(names) during the tour." : "you made \(made.count) things during the tour: \(names)\(more)."
            let q = Onboarding.body("\(what) bin \(made.count == 1 ? "it" : "them")? \(made.count == 1 ? "it goes" : "they go") to the Trash, so nothing's gone for good.",
                                    size: 13, color: Theme.text, width: inner, align: .left)
            stack.setCustomSpacing(12, after: stack.arrangedSubviews.last!)
            stack.addArrangedSubview(q)
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            row = NSStackView(views: [spacer, PillButton("keep", .secondary, target: self, action: #selector(keepClicked)),
                                      PillButton("bin \(made.count == 1 ? "it" : "them")", .primary, target: self, action: #selector(deleteClicked))])
        }
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: inner).isActive = true
        stack.setCustomSpacing(14, after: stack.arrangedSubviews.last!)
        stack.addArrangedSubview(row)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { party.addSymbolEffect(.bounce, options: .nonRepeating) }
    }

    /// The task's circle fills with a check, and "skip" turns into "next".
    func showDone() {
        markDone()
        taskIcon.addSymbolEffect(.bounce, options: .nonRepeating)
        if let footer, let old = skipButton {
            let next = PillButton("next", .primary, target: self, action: #selector(skipClicked))
            footer.insertArrangedSubview(next, at: footer.arrangedSubviews.firstIndex(of: old) ?? footer.arrangedSubviews.count)
            footer.removeArrangedSubview(old)
            old.removeFromSuperview()
            skipButton = next
        }
    }

    private func markDone() {
        taskIcon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Done")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        taskIcon.contentTintColor = .systemGreen
    }

    @objc private func showChapters(_ sender: NSView) {
        chapterMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }
    @objc private func skipClicked() { onSkip() }
    @objc private func pauseClicked() { onPause() }
    @objc private func gotItClicked() { onGotIt() }
    @objc private func deleteClicked() { onDelete() }
    @objc private func keepClicked() { onKeep() }
}

/// The tour's card: a small rounded panel of Unspool's own (solid page color, hairline border, soft
/// shadow) that floats beside the thing it's about. It never takes the keyboard, so clicking its
/// buttons leaves the caret where it was in the note. A popover was see-through: a dark desktop
/// behind it washed out the grey text in light mode.
final class TourPanel: NSPanel {
    private let card: NSViewController
    private var shown = false

    init(_ card: NSViewController) {
        self.card = card
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        let box = CardBox()
        let v = card.view
        v.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(v)
        NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: box.leadingAnchor), v.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                                     v.topAnchor.constraint(equalTo: box.topAnchor), v.bottomAnchor.constraint(equalTo: box.bottomAnchor)])
        contentView = box
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Puts the card beside `anchor` (screen coordinates): below it, or to its left, flipping above
    /// when there's no room below, and kept on screen.
    func show(over window: NSWindow, at anchor: NSRect, side: Tour.Side, avoiding others: [NSRect] = [], animated: Bool = true) {
        contentView?.layoutSubtreeIfNeeded()
        let size = card.view.fittingSize
        let gap: CGFloat = 10
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        var o: NSPoint
        switch side {
        case .below:
            o = NSPoint(x: anchor.midX - size.width / 2, y: anchor.minY - gap - size.height)
            if o.y < screen.minY + 8 { o.y = anchor.maxY + gap }
        case .center:
            o = NSPoint(x: anchor.midX - size.width / 2, y: anchor.midY - size.height / 2)
        case .left:
            o = NSPoint(x: anchor.minX - gap * 2.6 - size.width, y: anchor.midY - size.height / 2)
        }
        // Inside Unspool's window when it fits, and always on screen.
        let w = window.frame.insetBy(dx: 12, dy: 0)
        if w.width >= size.width { o.x = min(max(o.x, w.minX), w.maxX - size.width) }
        let wy = window.frame.insetBy(dx: 0, dy: 12)
        if side == .left, wy.height >= size.height { o.y = min(max(o.y, wy.minY), wy.maxY - 28 - size.height) }
        o.x = min(max(o.x, screen.minX + 8), screen.maxX - size.width - 8)
        o.y = min(max(o.y, screen.minY + 8), screen.maxY - size.height - 8)
        // Below anything it would cover, or above the anchor if there's no room down there.
        for r in others where NSRect(origin: o, size: size).intersects(r) {
            let under = r.minY - gap - size.height
            o.y = under >= screen.minY + 8 ? under : anchor.maxY + gap
        }
        setFrame(NSRect(origin: o, size: size), display: true)
        invalidateShadow()
        guard !shown else { return }
        shown = true
        window.addChildWindow(self, ordered: .above)
        if animated {
            alphaValue = 0
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                animator().alphaValue = 1
            }
        }
    }

    func dismiss() {
        parent?.removeChildWindow(self)
        orderOut(nil)
    }
}

/// A quiet spotlight: Unspool's window dims a little everywhere except a soft rounded cutout around what
/// the tour card is about. Clicks go straight through; it fades in and goes away with the card.
final class Spotlight: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(around target: NSRect, over window: NSWindow, below card: NSWindow?) {
        setFrame(window.frame, display: false)
        let v = NSView(frame: NSRect(origin: .zero, size: frame.size))
        v.wantsLayer = true
        // The window's own rounded corners, so the dim doesn't poke out past them.
        v.layer?.cornerRadius = 12
        v.layer?.cornerCurve = .continuous
        v.layer?.masksToBounds = true
        let hole = NSRect(x: target.minX - frame.minX, y: target.minY - frame.minY, width: target.width, height: target.height)
            .insetBy(dx: -8, dy: -6)
            .intersection(NSRect(origin: .zero, size: frame.size).insetBy(dx: 3, dy: 3))   // never off the window
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let shade = CAShapeLayer()
        let path = CGMutablePath()
        path.addRect(v.bounds)
        path.addRoundedRect(in: hole, cornerWidth: min(10, hole.height / 2), cornerHeight: min(10, hole.height / 2))
        shade.path = path
        shade.fillRule = .evenOdd
        shade.fillColor = NSColor.black.withAlphaComponent(dark ? 0.6 : 0.25).cgColor
        shade.frame = v.bounds
        v.layer?.addSublayer(shade)
        // A thin ring, so a quiet control (New Goal's grey button) still stands out in the hole.
        let ring = CAShapeLayer()
        let r = min(10, hole.height / 2)
        ring.path = CGPath(roundedRect: hole, cornerWidth: r, cornerHeight: r, transform: nil)
        ring.fillColor = nil
        ring.strokeColor = (dark ? NSColor.white.withAlphaComponent(0.55) : NSColor.black.withAlphaComponent(0.3)).cgColor
        ring.lineWidth = 1.5
        ring.frame = v.bounds
        v.layer?.addSublayer(ring)
        contentView = v
        alphaValue = 0
        window.addChildWindow(self, ordered: .above)
        // The card stays on top of the dim.
        if let card { window.removeChildWindow(card); window.addChildWindow(card, ordered: .above) }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.35
            animator().alphaValue = 1
        }
    }

    func dismiss() {
        parent?.removeChildWindow(self)
        orderOut(nil)
    }
}

/// The card's rounded, solid, hairline-bordered background.
final class CardBox: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    // The note's text cursor would show through: the card is never the key window, so cursor rects don't
    // apply here. An arrow over the card, the pointing hand over its buttons.
    override func cursorUpdate(with event: NSEvent) { setCursor(event) }
    override func mouseMoved(with event: NSEvent) { setCursor(event) }
    private func setCursor(_ event: NSEvent) {
        let hit = hitTest(convert(event.locationInWindow, from: nil).applying(.identity))
        let control = sequence(first: hit, next: { $0?.superview }).contains { $0 is NSButton }
        (control ? NSCursor.pointingHand : NSCursor.arrow).set()
    }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.background.cgColor
        layer?.borderColor = Theme.cardBorder.cgColor
    }
    // Clicks work the first time, even though the card is never the key window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}


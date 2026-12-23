import AppKit
import PencilKit
import AVKit
import Photos
import UnspoolCore

/// The writing surface: the text (scrolling under the window's glass toolbar), the backlinks
/// footer, the bottom bar and the toast.
/// Owns the open entry and its autosave.
@MainActor
final class EditorViewController: NSViewController, NSTextViewDelegate {
    struct OpenEntry {
        /// nil until the first keystroke is saved (no empty files on disk).
        var url: URL?
        var name: String
        var kind: EntryKind
        var front: Frontmatter?
        /// When a new entry was started (its `created`, even if the first save comes later).
        var started = Date()
        /// Word count at load / last save, to credit only new words to today.
        var baselineWords: Int
        /// The file's text when last read or written: what another device's edit is compared with.
        var savedBody = ""
    }

    /// #tags take the accent (Settings → Appearance).
    func applyAccent() {
        textView.needsDisplay = true
    }

    // MARK: Quiet page

    func applyQuiet() {
        updateStats()
        refreshFooter()
        showBar()
    }

    /// The bar under the page fades out while you type and comes back when the mouse moves.
    func showBar() {
        guard let bar, bar.alphaValue < 1 else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; bar.animator().alphaValue = 1 }
    }

    private func fadeBarWhileTyping() {
        guard let bar, bar.alphaValue > 0 else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.6; bar.animator().alphaValue = 0 }
    }

    /// Gentle questions for a blank page, one at a time ("need a nudge?"). Never written into the note.
    static let nudges = [
        "what's taking up space in your head?",
        "what made you smile today, even a little?",
        "what are you putting off, and why?",
        "how does your body feel right now?",
        "what's one thing you want to remember about today?",
        "what would make tomorrow a bit easier?",
        "who have you been thinking about?",
        "what are you looking forward to?",
        "what did today teach you?",
        "what haven't you said out loud yet?",
    ]

    private func nudge() {
        let current = textView.placeholder
        textView.placeholder = Self.nudges.filter { $0 != current }.randomElement()!
        textView.placeholderHint = ""
        textView.nudged = true
    }

    /// The first few notes also say how Unspool works; after that the page stays empty.
    func setJournalPlaceholder() {
        let written = vault.entries.filter { $0.kind == .journal }.count
        let new = written < 3
        textView.placeholder = new ? "Start typing whatever's on your mind" : Self.placeholders.randomElement()!
        // A note other notes link to shows them where the hint would go: no hint there.
        let linkedTo = entry.url != nil && !vault.backlinks(to: entry.name).isEmpty
        textView.placeholderHint = new && !linkedTo ? Self.firstNotesHint : ""
    }

    static let firstNotesHint = """
        Type @ to mention someone, [[ to link another note, # to tag it.
        The + up top adds a photo, a song, your mood or where you are.
        All your notes are in the sidebar: the button at the top right, or ⌘\\.
        """

    static let placeholders = [
        "Begin writing", "Pick a thought and go", "Start typing", "What's on your mind",
        "Just start", "Type your first thought", "Start with one sentence", "Just say it",
    ]

    let model: AppModel
    weak var host: MainWindowController?
    private(set) var entry: OpenEntry
    private(set) var dirty = false
    private var saveWork: DispatchWorkItem?
    private var entryUndo = UndoManager()

    let styler = MarkdownStyler()
    let hider = MarkupHider()
    var formatBar: FormatBar?
    private(set) var textView: EditorTextView!
    private(set) var scrollView: NSScrollView!
    /// The window's toolbar: the title and "date · words · streak" live there.
    weak var chrome: WindowToolbar?
    let toast = Toast()
    private let topFade = TopFade()
    private var topFadeHeight: NSLayoutConstraint!
    private(set) var bar: BottomBar!
    private var mouseInBar = false
    private let footer = BacklinksFooterView()
    private(set) var autocomplete: Autocomplete!
    private var autocorrect: Autocorrect!
    /// A programmatic fix in the middle of typing: typewriter mode re-centers once, after it.
    private var isQuietEdit = false

    private var timer: Timer?
    private var remaining = Settings.timerMinutes * 60
    var isTimerRunning: Bool { timer != nil }

    /// The open entry changed (opened, created on disk, renamed).
    var onEntryChanged: (() -> Void)?

    var vault: Vault { model.vault }

    init(model: AppModel) {
        self.model = model
        entry = OpenEntry(url: nil, name: Vault.defaultEntryName(), kind: .journal, front: nil, baselineWords: 0)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Views

    override func loadView() {
        let root = BackgroundView()
        root.color = Theme.background

        let sv = NSScrollView()
        sv.drawsBackground = false
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.scrollerStyle = .overlay
        sv.borderType = .noBorder
        // The text runs under the toolbar; `chromeTop` keeps the first line (and the scroller) below it.
        sv.automaticallyAdjustsContentInsets = false
        sv.translatesAutoresizingMaskIntoConstraints = false
        scrollView = sv

        // TextKit 1 on purpose: mature, light, and what the styling and attachment cells use.
        let tv = EditorTextView(usingTextLayoutManager: false)
        tv.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        tv.autoresizingMask = [.width]
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.lineFragmentPadding = 0
        tv.layoutManager?.allowsNonContiguousLayout = true
        tv.drawsBackground = false
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.smartInsertDeleteEnabled = false
        // Background text checking loads language-ID and prediction models (tens of MB).
        // All of it stays reachable from Edit ▸ Spelling / Substitutions.
        tv.isGrammarCheckingEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.isAutomaticTextCompletionEnabled = false
        tv.enabledTextCheckingTypes = 0
        tv.inlinePredictionType = .no
        tv.insertionPointColor = Theme.text
        tv.textStorage?.delegate = styler
        tv.layoutManager?.delegate = hider
        hider.enabled = Settings.hideMarkup && Settings.liveMarkdown
        tv.delegate = self
        tv.typewriterOwnsScroll = Settings.typewriter
        // Typewriter mode: a click on another line brings that line to the middle.
        tv.onClickPlacedCaret = { [weak self] in if Settings.typewriter { self?.centerCaret(animated: true) } }
        tv.onCenterSelection = { [weak self] in
            guard Settings.typewriter, let self else { return false }
            self.centerCaret(animated: true)
            return true
        }
        tv.onMouseSelected = { [weak self] in self?.showFormatBar() }
        tv.onOpenLink = { [weak self] in self?.openLink($0) }
        tv.onOpenTag = { [weak self] in self?.host?.showTag($0) }
        tv.onImportPasteboard = { [weak self] pb, index in self?.importPasteboard(pb, at: index) ?? false }
        tv.cardRect = { [weak self] index in self?.cardRect(at: index) }
        tv.onTableTab = { [weak self] forward in self?.moveInTable(forward: forward) ?? false }
        tv.onFoldsChanged = { [weak self] in self?.rememberFolds() }
        tv.onCardLayoutChanged = { [weak self] in
            guard let self, let storage = self.textView.textStorage else { return }
            self.styler.styleAll(storage)
            self.textView.layoutManager?.invalidateLayout(forCharacterRange: NSRange(location: 0, length: storage.length), actualCharacterRange: nil)
            self.textView.needsDisplay = true
        }
        tv.onRemoveCard = { [weak self] index in self?.removeCard(at: index) }
        tv.onPasteLoneLink = { [weak self] url in self?.pasteLinkCard(url) ?? false }
        tv.markdownForRange = { [weak self] range in
            guard let storage = self?.textView.textStorage else { return "" }
            return DocumentCodec.markdown(from: storage, range: range)
        }
        textView = tv
        sv.documentView = tv
        // The scroll view's own default cursor is the I-beam everywhere, even under the toolbar,
        // where it briefly won over the arrow on hover. The text view sets the I-beam where text is.
        sv.documentCursor = .arrow

        footer.isHidden = true
        footer.onOpen = { [weak self] name in self?.openLink(name) }
        footer.onToggle = { [weak self] in self?.updatePadding() }
        tv.addSubview(footer)
        tv.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(textFrameChanged(_:)),
                                               name: NSView.frameDidChangeNotification, object: tv)

        toast.translatesAutoresizingMaskIntoConstraints = false
        let b = BottomBar()
        b.translatesAutoresizingMaskIntoConstraints = false
        b.onHover = { [weak self] inside in
            guard let self else { return }
            self.mouseInBar = inside
            if self.isTimerRunning { self.bar.setVisible(inside) }
        }
        b.timerButton.onReset = { [weak self] in self?.resetTimer() }
        b.timerButton.onScroll = { [weak self] step in self?.adjustTimer(by: step) }
        bar = b

        topFade.translatesAutoresizingMaskIntoConstraints = false
        topFadeHeight = topFade.heightAnchor.constraint(equalToConstant: 0)

        root.addSubview(sv)
        root.addSubview(topFade)
        root.addSubview(b)
        root.addSubview(toast)
        sv.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)),
                                               name: NSView.boundsDidChangeNotification, object: sv.contentView)
        NSLayoutConstraint.activate([
            sv.topAnchor.constraint(equalTo: root.topAnchor),
            topFade.topAnchor.constraint(equalTo: root.topAnchor),
            topFade.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topFade.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topFadeHeight,
            sv.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sv.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            // The text stops at the bar, so the bar never sits on top of text (or its I-beam).
            sv.bottomAnchor.constraint(equalTo: b.topAnchor),

            b.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            b.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            b.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            b.heightAnchor.constraint(equalToConstant: 44),

            toast.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: b.topAnchor, constant: -12),
            toast.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 20),
        ])
        view = root

        autocomplete = Autocomplete(editor: self)
        autocorrect = Autocorrect(editor: self)
        tv.onDidInsertText = { [weak self] in self?.autocorrect.didType() }
        tv.onWillInsertText = { [weak self] typed in self?.autocomplete.finishBeforeNextTrigger(typed) }
        tv.onNudge = { [weak self] in self?.nudge() }
        NotificationCenter.default.addObserver(forName: Settings.quietChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyQuiet() }
        }
        // The bar comes back when the mouse moves.
        NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] e in
            if let self, e.window === self.view.window { self.showBar() }
            return e
        }
        applyFont()
        bar.refreshFonts()
        bar.refreshThemeIcon()
        updateTimerLabel()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // Autoresizing adds the clip view's growth to the text view's initial width;
        // pin it to the visible width instead.
        let width = scrollView.contentSize.width
        if abs(textView.frame.width - width) > 0.5 {
            textView.setFrameSize(NSSize(width: width, height: textView.frame.height))
        }
        textView.minSize = NSSize(width: 0, height: scrollView.contentSize.height)
        updatePadding()
        followVideo()
    }

    @objc private func textFrameChanged(_ n: Notification) { layoutFooter() }

    private var lineHeight: CGFloat { styler.baseFont.pointSize * 1.5 }

    /// How much of the top the toolbar covers (none in full screen, where it hides).
    var chromeTop: CGFloat {
        guard let window = view.window, let content = window.contentView else { return 0 }
        return max(0, content.bounds.height - window.contentLayoutRect.maxY)
    }

    /// The middle of the part of the window that isn't under the toolbar.
    private var visibleMiddle: CGFloat {
        let top = chromeTop
        return top + (scrollView.contentSize.height - top) / 2
    }

    /// Toolbar height last seen outside full screen.
    private var windowedChromeTop: CGFloat = 52

    func updatePadding() {
        let top = chromeTop
        let fullScreen = view.window?.styleMask.contains(.fullScreen) == true
        if !fullScreen, top > 0 { windowedChromeTop = top }
        // In full screen the toolbar is hidden but slides down with the menu bar when the
        // mouse reaches the top, so leave room for both above the first line.
        let textTop = fullScreen ? max(top, windowedChromeTop + max(NSStatusBar.system.thickness, view.window?.screen?.safeAreaInsets.top ?? 0, 24)) : top
        let visible = scrollView.contentSize.height - top
        let footerSpace = footer.isHidden ? 0 : footer.contentHeight + 56
        if Settings.typewriter {
            textView.topPadding = max(textTop + 32, floor(visible / 2 + top - lineHeight))
            textView.bottomPadding = floor(visible / 2) + footerSpace
        } else {
            textView.topPadding = textTop + 32
            textView.bottomPadding = 80 + footerSpace
        }
        if scrollView.scrollerInsets.top != top { scrollView.scrollerInsets = NSEdgeInsets(top: top, left: 0, bottom: 0, right: 0) }
        let fade = top > 0 ? top + 22 : 0
        if topFadeHeight.constant != fade {
            topFadeHeight.constant = fade
            topFade.solid = top * 0.7
        }
        layoutFooter()
    }

    /// Places the backlinks list just under the last line of text.
    private func layoutFooter() {
        guard !footer.isHidden, let lm = textView.layoutManager, let tc = textView.textContainer else { return }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        let x = textView.textContainerOrigin.x
        let width = textView.bounds.width - 2 * x
        footer.frame = NSRect(x: x, y: textView.textContainerOrigin.y + used.maxY + 56,
                              width: width, height: footer.contentHeight)
    }

    // MARK: Fonts & theme

    func applyFont() {
        let font = Theme.editorFont()
        styler.setFont(font)
        textView.placeholderFont = font
        textView.typingAttributes = styler.baseAttributes
        textView.defaultParagraphStyle = styler.paragraph
        if let storage = textView.textStorage { styler.styleAll(storage) }
        updatePadding()
    }

    func restyle() {
        styler.liveMarkdown = Settings.liveMarkdown
        if let storage = textView.textStorage { styler.styleAll(storage) }
        hider.setEnabled(Settings.hideMarkup && Settings.liveMarkdown, in: textView)
    }

    // MARK: Opening entries

    func open(_ meta: EntryMeta) {
        if meta.url != entry.url { adoptHeadingName() }
        saveNow()
        guard let (front, body) = try? vault.load(meta.url) else { NSSound.beep(); return }
        entry = OpenEntry(url: meta.url, name: meta.name, kind: meta.kind, front: front, baselineWords: meta.wordCount, savedBody: body)
        setBody(body, caretAtEnd: true)
        AppModel.trimMemorySoon()
    }

    /// A fresh, unsaved entry, dated now (an empty unsaved one open now is simply replaced:
    /// it was never written to disk).
    func newEntry(kind: EntryKind = .journal, name: String? = nil) {
        adoptHeadingName()
        saveNow()
        let base = name.map(Vault.sanitize) ?? Vault.defaultEntryName()
        entry = OpenEntry(url: nil, name: vault.uniqueName(base.isEmpty ? Vault.defaultEntryName() : base),
                          kind: kind, front: nil, baselineWords: 0)
        setBody("", caretAtEnd: true)
    }

    /// A new entry whose grey placeholder is `prompt` (from the Write widget). Nothing is written into the note.
    func newEntry(prompt: String) {
        newEntry()
        textView.placeholder = prompt
        textView.placeholderHint = ""
        textView.showsNudge = false
        textView.needsDisplay = true
        view.window?.makeFirstResponder(textView)
    }

    /// Today's newest journal entry, or a new one.
    func openToday() {
        if let today = model.todaysEntry() {
            if entry.url != today.url { open(today) }
        } else {
            newEntry()
        }
    }

    func reloadFromDiskIfUnchanged() {
        guard let url = entry.url, !dirty else { return }
        guard let (front, body) = try? vault.load(url) else { return }
        // The file drops spaces at the very end (see Vault.save): that alone isn't a change.
        if body == Vault.trimmingTrailingSpaces(DocumentCodec.markdown(from: textView.textStorage!)) { entry.front = front; entry.savedBody = body; return }
        entry.front = front
        entry.baselineWords = TextStats.bodyWordCount(body)
        entry.savedBody = body
        replaceBody(body)
    }

    /// Shows a newer text of the open note, with the caret and the page where they were.
    private func replaceBody(_ body: String) {
        let old = textView.string
        let caret = textView.selectedRange().location
        let top = scrollView.contentView.bounds.origin
        setBody(body, caretAtEnd: false)
        textView.setSelectedRange(NSRange(location: TextMerge.caret(caret, from: old, to: textView.string), length: 0))
        guard !Settings.typewriter else { return centerCaretNow(animated: false) }
        scrollView.contentView.scroll(to: scrollView.contentView.constrainBoundsRect(NSRect(origin: top, size: scrollView.contentView.bounds.size)).origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func setBody(_ body: String, caretAtEnd: Bool) {
        autocomplete.dismiss()
        stopVideo()
        entryUndo = UndoManager()
        let storage = textView.textStorage!
        let attributed = DocumentCodec.attributed(fromMarkdown: body, vault: vault, attributes: styler.baseAttributes)
        storage.setAttributedString(attributed)
        styler.styleAll(storage)
        if let path = entry.url?.path { textView.applyFolds(Settings.folds(for: path)) }
        textView.typingAttributes = styler.baseAttributes
        dirty = false
        switch entry.kind {
        case .person: textView.placeholderHint = ""; textView.placeholder = "Notes about \(entry.name)…"
        case .habit: textView.placeholderHint = ""; textView.placeholder = "Why \(entry.name), how it's going, links… Log days in the chart under the list."
        case .journal: setJournalPlaceholder()
        }
        textView.showsNudge = entry.kind == .journal
        // Lay out everything first (text, cards, the footer and the padding it needs), then place
        // the page once. Scrolling before the footer was measured, or centering a frame later,
        // showed one position and then jumped to another.
        refreshChrome()
        refreshFooter()
        if let lm = textView.layoutManager, let tc = textView.textContainer { lm.ensureLayout(for: tc) }
        textView.layoutSubtreeIfNeeded()
        let end = NSRange(location: storage.length, length: 0)
        if caretAtEnd { textView.setSelectedRange(end) }
        scrollView.contentView.scroll(to: .zero)
        if Settings.typewriter {
            textView.typewriterOwnsScroll = true
            centerCaretNow(animated: false)
        } else if caretAtEnd, storage.length > 0 {
            textView.scrollRangeToVisible(end)
        }
        scrollView.reflectScrolledClipView(scrollView.contentView)
        view.window?.makeFirstResponder(textView)
        onEntryChanged?()
    }

    func refreshChrome() {
        view.window?.title = entry.name
        updateStats()
    }

    // MARK: Saving

    func textDidChange(_ notification: Notification) {
        fadeBarWhileTyping()
        dirty = true
        followVideo()
        textView.unfoldOrphans()
        if !textView.foldedHeadings.isEmpty || !Settings.folds(for: entry.url?.path ?? "").isEmpty { rememberFolds() }
        showMathAnswer()
        if formatBar?.isHidden == false, NSApp.currentEvent?.type == .keyDown { hideFormatBar() }
        scheduleSave()
        updateStats()
        if isTimerRunning, !mouseInBar { bar.setVisible(false) }
        autocomplete.textDidChange()
        autocorrect.textDidChange()
        if Settings.typewriter, !isQuietEdit { centerCaret(animated: true) }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    /// `evenIfEmpty`: create the file now though nothing's written (a note you named, to keep).
    func saveNow(evenIfEmpty: Bool = false) {
        saveWork?.cancel()
        saveWork = nil
        guard dirty || (evenIfEmpty && entry.url == nil), let storage = textView.textStorage else { return }
        let body = DocumentCodec.markdown(from: storage)
        if entry.url == nil {
            // Lazy creation: the file appears with the first real character.
            if !evenIfEmpty, body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { dirty = false; return }
            if vault.isNameTaken(entry.name) { entry.name = vault.uniqueName(entry.name) }
            entry.url = vault.url(forName: entry.name, kind: entry.kind)
            if entry.front == nil { entry.front = Frontmatter(created: Date(timeIntervalSince1970: floor(entry.started.timeIntervalSince1970))) }
        }
        do {
            let wasNew = vault.entry(at: entry.url!) == nil
            // Another device's edit may have arrived while this one was being typed: keep both.
            let (merged, header) = Vault.reconcile(body: body, front: entry.front, base: entry.savedBody, onDisk: try? vault.load(entry.url!))
            let (meta, front) = try vault.save(url: entry.url!, kind: entry.kind, body: merged, front: header)
            entry.front = front
            dirty = false
            // Only the words written here count for this Mac.
            if entry.kind == .journal { model.activity.add(words: TextStats.bodyWordCount(body) - entry.baselineWords) }
            entry.baselineWords = meta.wordCount
            entry.savedBody = Vault.trimmingTrailingSpaces(merged)
            if entry.savedBody != Vault.trimmingTrailingSpaces(body) { textView.unmarkText(); replaceBody(entry.savedBody) }
            model.indexDidChange()
            if wasNew { refreshChrome(); onEntryChanged?() }
        } catch {
            NSSound.beep()
            flash("Couldn't save: \(error.localizedDescription)")
        }
    }

    /// The toolbar's title, and "Fri, 4 Dec · 10 words · 2-day streak" under it.
    func updateStats() {
        // A goal's note: where it stands, not the day it was made.
        if entry.kind == .habit, entry.url != nil, let meta = entry.url.flatMap({ vault.entry(at: $0) }) {
            chrome?.setTitle(entry.name, subtitle: Habit.summary(for: meta, in: vault.entries))
            return
        }
        let words = TextStats.bodyWordCount(textView.string)
        let day = entry.front?.created ?? entry.started
        var parts = [day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + ", "
            + day.formatted(date: .omitted, time: .shortened)]
        if words > 0, !Settings.quietPage { parts.append(words == 1 ? "1 word" : "\(words.formatted()) words") }
        let streak = model.activity.log.streak()
        if streak > 0, Settings.showStreaks, !Settings.quietPage { parts.append("\(streak)-day streak") }
        chrome?.setTitle(entry.name, subtitle: parts.joined(separator: " · "))
    }

    var isPinned: Bool { entry.front?.isPinned ?? false }

    /// Pins the open note to the top of the list (`pinned: true`), without changing when it was edited.
    func setPinned(_ on: Bool) {
        if entry.url == nil {
            if entry.front == nil { entry.front = Frontmatter(created: Date(timeIntervalSince1970: floor(entry.started.timeIntervalSince1970))) }
            entry.front?.isPinned = on
            saveNow(evenIfEmpty: true)
        } else {
            saveNow()
            guard let url = entry.url else { return }
            do { try vault.setPinned(on, at: url) } catch { NSSound.beep(); return }
            if entry.front == nil { entry.front = Frontmatter(created: date) }
            entry.front?.isPinned = on
        }
        model.indexDidChange()
        onEntryChanged?()
    }

    /// The note's date and time (its `created`, which decides the day it's listed under).
    var date: Date { entry.front?.created ?? entry.started }

    /// Moves the note to another date and time. A note still called by its automatic name
    /// ("7th December 2026, 10:53") is renamed to match, and links to it follow.
    func changeDate(to newDate: Date) {
        let date = Date(timeIntervalSince1970: floor(newDate.timeIntervalSince1970))
        guard date != self.date else { return }
        let followName = Vault.isDefaultName(entry.name)
        if entry.url == nil {
            entry.started = date
        } else {
            if entry.front == nil { entry.front = Frontmatter(created: date) } else { entry.front?.created = date }
            dirty = true
            saveNow()
        }
        if followName {
            var name = Vault.defaultEntryName(date)
            if name.lowercased() != entry.name.lowercased(), vault.isNameTaken(name) { name = vault.uniqueName(name) }
            if name != entry.name { try? rename(nil, to: name) }
        }
        refreshChrome()
        model.indexDidChange()
        onEntryChanged?()
    }

    /// A short message in a glass capsule at the bottom, for two seconds.
    func flash(_ message: String) { toast.show(message) }

    // MARK: Rename & trash

    /// Renames `meta` (or the open entry when nil) and fixes links everywhere, including
    /// in the open text.
    func rename(_ meta: EntryMeta?, to newName: String) throws {
        let isCurrent = meta == nil || meta?.url == entry.url
        if isCurrent, entry.url == nil {
            let clean = Vault.sanitize(newName)
            guard !clean.isEmpty else { throw VaultError.invalidName }
            if clean.lowercased() != entry.name.lowercased(), vault.isNameTaken(clean) { throw VaultError.nameTaken(clean) }
            entry.name = clean
            // Naming a note means keeping it: it's saved (and listed in the sidebar) right away.
            saveNow(evenIfEmpty: true)
            refreshChrome()
            onEntryChanged?()
            return
        }
        saveNow()
        guard let target = meta ?? entry.url.flatMap(vault.entry(at:)) else { return }
        let (renamed, _) = try vault.rename(target, to: newName, skipping: entry.url)
        // Folds follow the note to its new file name.
        let folds = Settings.folds(for: target.url.path)
        if !folds.isEmpty { Settings.setFolds([], for: target.url.path); Settings.setFolds(folds, for: renamed.url.path) }
        if isCurrent {
            entry.url = renamed.url
            entry.name = renamed.name
        }
        rewriteLinksInEditor(from: target.name, to: renamed.name)
        saveNow()
        refreshChrome()
        refreshFooter()
        model.indexDidChange()
        onEntryChanged?()
    }

    /// A journal note that starts with "# Lisbon trip" takes that heading as its name: its file
    /// becomes "Lisbon trip.md" and [[links]] to it follow. Done when you leave the note, not
    /// while you type, so the file isn't renamed on every keystroke.
    func adoptHeadingName() {
        guard entry.kind == .journal, let storage = textView.textStorage,
              let title = Vault.leadingHeading(DocumentCodec.markdown(from: storage)) else { return }
        var name = Vault.sanitize(title)
        guard !name.isEmpty, name != entry.name else { return }
        if name.lowercased() != entry.name.lowercased(), vault.isNameTaken(name) {
            // Already "Lisbon trip 2" because another note has the name: leave it be.
            if entry.name.hasPrefix(name + " "), Int(entry.name.dropFirst(name.count + 1)) != nil { return }
            name = vault.uniqueName(name)
        }
        try? rename(nil, to: name)
    }

    private func rewriteLinksInEditor(from old: String, to new: String) {
        guard let storage = textView.textStorage else { return }
        let key = LinkParser.key(old)
        let ranges = LinkParser.links(in: storage.string).filter { $0.key == key }.map(\.targetRange)
        guard !ranges.isEmpty else { return }
        let selection = textView.selectedRange()
        for r in ranges.reversed() {
            textView.replace(r, with: NSAttributedString(string: new, attributes: styler.baseAttributes), selectAfter: false)
        }
        let delta = (new.utf16.count - old.utf16.count) * ranges.filter { $0.location < selection.location }.count
        textView.setSelectedRange(NSRange(location: max(0, selection.location + delta), length: 0))
    }

    /// Moves the open entry to the Trash and opens the next most recent one.
    func trashCurrent() {
        saveWork?.cancel()
        if let url = entry.url, let meta = vault.entry(at: url) {
            do { try vault.trash(meta) } catch { NSSound.beep(); return }
            model.indexDidChange()
        }
        dirty = false
        entry.url = nil
        if let next = vault.entries.filter({ $0.kind == entry.kind }).max(by: { $0.updated < $1.updated }) {
            open(next)
        } else {
            entry = OpenEntry(url: nil, name: vault.uniqueName(Vault.defaultEntryName()), kind: .journal, front: nil, baselineWords: 0)
            setBody("", caretAtEnd: true)
        }
    }

    // MARK: Links & backlinks

    func openLink(_ target: String) {
        if let meta = vault.entry(named: target) {
            open(meta)
        } else {
            // Like Obsidian: following a link to nothing starts that note.
            newEntry(kind: .journal, name: target)
        }
    }

    func refreshFooter() {
        if entry.kind == .habit { updateStats() }
        // A quiet page is just the note: no linked/similar line under a journal note (a person's or a
        // goal's page is that list, so it stays).
        let quiet = Settings.quietPage && entry.kind == .journal
        let sources = entry.url == nil || quiet ? [] : vault.backlinks(to: entry.name)
        // Never listed twice: a habit's days (by tag) could also share a person with it.
        let listed = Set(sources.map(\.url))
        let related = quiet ? [] : (entry.url.flatMap { vault.entry(at: $0) }.map { vault.related(to: $0) } ?? []).filter { !listed.contains($0.meta.url) }
        let width = max(200, textView.bounds.width - 2 * textView.textContainerOrigin.x)
        let measured = entry.kind == .habit && entry.url.flatMap { vault.entry(at: $0) }.map { Habit.isMeasured($0, in: vault.entries) } == true
        footer.update(title: entry.kind == .person ? "Mentioned in" : entry.kind == .habit ? (measured ? "Logged" : "Days done") : "Linked from",
                      sources: sources, related: related, target: entry.name, width: width)
        updatePadding()
    }

    // MARK: Format bar

    @objc private func scrolled(_ n: Notification) { hideFormatBar() }

    func hideFormatBar() { formatBar?.isHidden = true }

    /// Floats the format bar just above the first line of the selection.
    func showFormatBar() {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return }
        let sel = textView.selectedRange()
        guard sel.length > 0 else { return hideFormatBar() }
        let bar = formatBar ?? {
            let b = FormatBar(target: self)
            b.translatesAutoresizingMaskIntoConstraints = true
            view.addSubview(b)
            formatBar = b
            return b
        }()
        bar.isHidden = false
        bar.layoutSubtreeIfNeeded()
        let size = bar.fittingSize
        let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: sel.location, length: 1), actualCharacterRange: nil)
        var line = lm.boundingRect(forGlyphRange: glyphs, in: tc)
        line.origin.x += textView.textContainerOrigin.x
        line.origin.y += textView.textContainerOrigin.y
        let inRoot = textView.convert(line, to: view)
        let column = textView.convert(NSRect(x: textView.textContainerOrigin.x, y: 0, width: textView.columnWidth, height: 1), to: view)
        var x = inRoot.minX - 8
        x = min(max(column.minX - 12, x), view.bounds.width - size.width - 12)
        // Root view isn't flipped: "above" is a larger y.
        var y = inRoot.maxY + 6
        if y + size.height > view.bounds.height - chromeTop - 8 { y = inRoot.minY - size.height - 6 }
        bar.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    // MARK: Typewriter scrolling

    func textViewDidChangeSelection(_ notification: Notification) {
        if let answer = textView.mathAnswer, textView.selectedRange() != NSRange(location: answer.at, length: 0) { textView.mathAnswer = nil }
        autocomplete.selectionDidChange()
        if textView.selectedRange().length == 0 { hideFormatBar() }
        hider.reveal(selection: textView.selectedRange(), in: textView)
        if Settings.typewriter, !isQuietEdit, NSApp.currentEvent?.type == .keyDown { centerCaret(animated: true) }
    }

    /// Runs an edit made on the user's behalf without the scroll reactions meant for typing.
    func quietly(_ edit: () -> Void) {
        isQuietEdit = true
        edit()
        isQuietEdit = false
        if Settings.typewriter { centerCaret(animated: true) }
    }

    /// Set while a centering is queued for the end of this event, so one keystroke
    /// (text change + selection change) scrolls once, not twice.
    private var centerQueued = false
    private var centerAnimated = false
    /// Where a running scroll animation is headed, so a new one doesn't restart it.
    private var scrollTarget: CGFloat?

    func centerCaret(animated: Bool) {
        textView.typewriterOwnsScroll = Settings.typewriter
        centerAnimated = centerQueued ? (centerAnimated && animated) : animated
        guard !centerQueued else { return }
        centerQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.centerQueued = false
            self.centerCaretNow(animated: self.centerAnimated)
        }
    }

    private func centerCaretNow(animated: Bool) {
        guard let lm = textView.layoutManager, let storage = textView.textStorage else { return }
        let loc = textView.selectedRange().location
        var rect: NSRect
        if storage.length == 0 || (loc >= storage.length && lm.extraLineFragmentTextContainer != nil) {
            rect = lm.extraLineFragmentRect
            if rect.isEmpty, storage.length > 0 {
                rect = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: storage.length - 1), effectiveRange: nil)
            }
        } else {
            let glyph = lm.glyphIndexForCharacter(at: min(loc, storage.length - 1))
            rect = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        let y = rect.midY + textView.textContainerOrigin.y - visibleMiddle
        let clip = scrollView.contentView
        let target = NSPoint(x: clip.bounds.origin.x, y: max(0, floor(y)))
        if let t = scrollTarget, abs(t - target.y) <= 1 { return }
        guard abs(target.y - clip.bounds.origin.y) > 1 else { return }
        if animated {
            scrollTarget = target.y
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                ctx.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(target)
            } completionHandler: { [weak self] in
                guard let self else { return }
                if self.scrollTarget == target.y { self.scrollTarget = nil }
                self.scrollView.reflectScrolledClipView(clip)
            }
        } else {
            scrollTarget = nil
            clip.setBoundsOrigin(target)
            scrollView.reflectScrolledClipView(clip)
        }
    }

    // MARK: NSTextViewDelegate

    func undoManager(for view: NSTextView) -> UndoManager? { entryUndo }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if autocomplete.handle(commandSelector) { return true }
        if autocorrect.handle(commandSelector) { return true }
        // Typewriter mode: Esc brings the caret back to the middle after scrolling away.
        if Settings.typewriter, commandSelector == #selector(NSResponder.cancelOperation(_:))
            || commandSelector == #selector(NSTextView.complete(_:)) {
            centerCaret(animated: true)
            return true
        }
        return false
    }

    func textView(_ textView: NSTextView, clickedOn cell: any NSTextAttachmentCellProtocol, in cellFrame: NSRect, at charIndex: Int) {
        if let g = cell as? GalleryCell, let a = cell.attachment as? GalleryAttachment, let window = view.window {
            let point = textView.convert(NSApp.currentEvent?.locationInWindow ?? .zero, from: nil)
            GalleryViewer.show(a.urls, at: g.picture(at: point) ?? 0, over: window)
            return
        }
        if let v = cell as? VideoAttachmentCell, let a = cell.attachment {
            playVideo(v, attachment: a)
            return
        }
        if let audio = cell as? AudioAttachmentCell {
            audio.click(at: textView.convert(NSApp.currentEvent?.locationInWindow ?? .zero, from: nil))
            return
        }
        if let a = cell.attachment as? UnspoolAttachment { host?.quickLook(vault.attachmentURL(named: a.name)) }
        if let a = cell.attachment as? SongAttachment { a.open() }
        if let a = cell.attachment as? PlaceAttachment { a.open() }
        if let a = cell.attachment as? WebAttachment { a.open() }
    }

    /// Where a song card, place banner, picture or file card is drawn (in the text view), for the
    /// ✕ that shows when the mouse is over it. nil for anything else.
    func cardRect(at index: Int) -> NSRect? {
        guard let lm = textView.layoutManager, let tc = textView.textContainer, let storage = textView.textStorage,
              index < storage.length else { return nil }
        let inset: CGFloat
        switch storage.attribute(.attachment, at: index, effectiveRange: nil) {
        case is SongAttachment, is WebAttachment: inset = Cards.songMargin
        case is PlaceAttachment: inset = Cards.placeMargin
        case is GalleryAttachment: inset = GalleryCell.padding
        case let a as UnspoolAttachment:
            inset = a.attachmentCell is ImageAttachmentCell || a.attachmentCell is VideoAttachmentCell || a.attachmentCell is PDFAttachmentCell ? 10 : 6
        default: return nil
        }
        let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        var rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
        rect.origin.x += textView.textContainerOrigin.x
        rect.origin.y += textView.textContainerOrigin.y
        return rect.insetBy(dx: 0, dy: inset)
    }

    // MARK: Folds

    /// Which headings are folded, kept per note (on this Mac) so they're folded next time too.
    func rememberFolds() {
        guard let path = entry.url?.path else { return }
        Settings.setFolds(textView.foldedHeadings, for: path)
    }

    // MARK: Transcripts

    /// Puts a recording's transcript under its card, as a quote. If the note was switched meanwhile,
    /// the card isn't here: the transcript is dropped (the recording stays).
    func insertTranscript(_ text: String, after name: String) {
        guard let storage = textView.textStorage else { return }
        var index: Int?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if (value as? UnspoolAttachment)?.name == name { index = range.location; stop.pointee = true }
        }
        guard let index else { return }
        let caret = textView.selectedRange()
        let quote = NSAttributedString(string: "\n> " + text.replacingOccurrences(of: "\n", with: " "), attributes: styler.baseAttributes)
        textView.replace(NSRange(location: index + 1, length: 0), with: quote, selectAfter: false)
        if caret.location > index { textView.setSelectedRange(NSRange(location: caret.location + quote.length, length: caret.length)) }
        flash("Transcript added")
    }

    // MARK: Math results

    /// Just typed "=" after a sum: show its answer in grey (Tab keeps it).
    private func showMathAnswer() {
        let sel = textView.selectedRange()
        let ns = textView.string as NSString
        guard sel.length == 0, sel.location > 0, ns.character(at: sel.location - 1) == 61 else { textView.mathAnswer = nil; return }
        let line = ns.lineRange(for: NSRange(location: sel.location - 1, length: 0))
        let before = ns.substring(with: NSRange(location: line.location, length: sel.location - 1 - line.location))
        textView.mathAnswer = MathLine.answer(before: before).map { (sel.location, $0) }
    }

    // MARK: Video

    /// The video playing in place, over its card. One at a time; gone when the note changes.
    private var player: (view: AVPlayerView, attachment: NSTextAttachment)?

    private func playVideo(_ cell: VideoAttachmentCell, attachment: NSTextAttachment) {
        stopVideo()
        let pv = AVPlayerView(frame: cell.videoRect)
        pv.controlsStyle = .inline
        pv.showsFullScreenToggleButton = true
        pv.wantsLayer = true
        pv.layer?.cornerRadius = 8
        pv.layer?.masksToBounds = true
        pv.player = AVPlayer(url: cell.url)
        textView.addSubview(pv)
        player = (pv, attachment)
        followVideo()
        pv.player?.play()
    }

    func stopVideo() {
        guard let player else { return }
        player.view.player?.pause()
        player.view.player = nil
        player.view.removeFromSuperview()
        self.player = nil
    }

    /// Keeps the player on its card as the text moves; stops it if the card was deleted.
    private func followVideo() {
        guard let player, let storage = textView.textStorage else { return }
        var index: Int?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if (value as? NSTextAttachment) === player.attachment { index = range.location; stop.pointee = true }
        }
        guard let index, let rect = cardRect(at: index) else { return stopVideo() }
        if player.view.frame != rect { player.view.frame = rect }
    }

    // MARK: Galleries

    /// A picture (single or gallery) at `index`, as file names.
    private func pictureNames(at index: Int) -> [String]? {
        guard let storage = textView.textStorage, index >= 0, index < storage.length else { return nil }
        switch storage.attribute(.attachment, at: index, effectiveRange: nil) {
        case let g as GalleryAttachment: return g.names
        case let a as UnspoolAttachment where a.attachmentCell is ImageAttachmentCell && !HandwritingPage.isPage(vault.attachmentURL(named: a.name)): return [a.name]
        default: return nil
        }
    }

    private func pictures(_ names: [String]) -> NSAttributedString {
        let base = styler.baseAttributes
        if names.count == 1 { return DocumentCodec.attachmentString(name: names[0], width: nil, vault: vault, attributes: base) }
        let s = NSMutableAttributedString(attachment: GalleryAttachment(names: names, vault: vault))
        s.addAttributes(base, range: NSRange(location: 0, length: s.length))
        return s
    }

    /// The gallery's pictures, each back on its own line.
    @objc private func splitGallery(_ sender: NSMenuItem) {
        guard let index = sender.representedObject as? Int, let names = pictureNames(at: index), names.count > 1 else { return }
        let out = NSMutableAttributedString()
        for (i, name) in names.enumerated() {
            if i > 0 { out.append(NSAttributedString(string: "\n", attributes: styler.baseAttributes)) }
            out.append(pictures([name]))
        }
        textView.replace(NSRange(location: index, length: 1), with: out, selectAfter: false)
    }

    /// The picture at `index` joins the picture or gallery on the line just above it.
    @objc private func joinGalleryAbove(_ sender: NSMenuItem) {
        guard let index = sender.representedObject as? Int, let above = pictureAbove(index),
              let mine = pictureNames(at: index), let theirs = pictureNames(at: above) else { return }
        textView.replace(NSRange(location: above, length: index - above + 1), with: pictures(theirs + mine), selectAfter: false)
    }

    /// The picture or gallery alone on the line right above the one at `index`, if there is one.
    private func pictureAbove(_ index: Int) -> Int? {
        let ns = textView.string as NSString
        guard index >= 2, ns.character(at: index - 1) == 10, pictureNames(at: index - 2) != nil,
              index - 2 == 0 || ns.character(at: index - 3) == 10 else { return nil }
        return index - 2
    }

    /// The ✕ on a card: takes it (and its line) out of the note. ⌘Z brings it back. A picture's
    /// file stays in attachments/.
    func removeCard(at index: Int) {
        let ns = textView.string as NSString
        guard index < ns.length else { return }
        var range = NSRange(location: index, length: 1)
        if NSMaxRange(range) < ns.length, ns.character(at: NSMaxRange(range)) == 10 {
            range.length += 1
        } else if range.location > 0, ns.character(at: range.location - 1) == 10 {
            range.location -= 1
            range.length += 1
        }
        textView.replace(range, with: NSAttributedString(string: ""), selectAfter: false)
        textView.setSelectedRange(NSRange(location: min(range.location, (textView.string as NSString).length), length: 0))
    }

    /// Puts a song card on its own line at the caret; typing carries on below it.
    func insertSong(_ song: Song) { insertCard(DocumentCodec.songString(song, attributes: styler.baseAttributes)) }

    /// Puts a watched video or a link card on its own line at the caret.
    func insertWeb(_ web: WebCard) { insertCard(DocumentCodec.webString(web, attributes: styler.baseAttributes)) }

    /// A link pasted alone on an empty line: it goes in as typed, then turns into a card once the
    /// page's title comes back (a song card for Spotify and Apple Music links). ⌘Z brings the bare link back.
    func pasteLinkCard(_ url: URL) -> Bool {
        let ns = textView.string as NSString
        let sel = textView.selectedRange()
        let line = ns.substring(with: ns.lineRange(for: NSRange(location: sel.location, length: 0)))
        guard line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let text = url.absoluteString
        // The card will take the whole line: put the caret on the next line now, so it doesn't jump
        // there when the card shows up.
        textView.replace(sel, with: NSAttributedString(string: text + "\n", attributes: styler.baseAttributes))
        let range = NSRange(location: sel.location, length: (text as NSString).length)
        let note = entry.name
        let isSong = Song(link: url, title: "-", artist: "") != nil
        let probe = WebCard(kind: .link, title: "-", subtitle: "", url: url)
        // YouTube: its oEmbed is a small, quick answer (title, channel, thumbnail), so the card shows up
        // almost at once; the page is still read afterwards for the site icon.
        if probe.isYouTube, !isSong {
            Task { @MainActor [weak self] in
                guard let info = await Self.youTubeInfo(url), let title = info.title else { self?.cardFromPage(url, probe, range, text, note, isSong); return }
                if let thumb = info.thumbnail { LinkPreviews.shared.savePicture(from: thumb, key: probe.cacheKey) }
                guard let self else { return }
                let web = WebCard(kind: .link, title: title, subtitle: info.channel ?? WebCard.site(of: url), url: url)
                self.swapLink(range, text: text, note: note, for: DocumentCodec.webString(web, attributes: self.styler.baseAttributes))
                LinkPreviews.shared.fetch(url, key: probe.cacheKey) { _ in }
            }
            return true
        }
        cardFromPage(url, probe, range, text, note, isSong)
        return true
    }

    /// The card from the page itself: its title (and for a song link, title and artist).
    private func cardFromPage(_ url: URL, _ probe: WebCard, _ range: NSRange, _ text: String, _ note: String, _ isSong: Bool) {
        // Two readers race: the page's own <title>/og:title, read directly (usually well under a second),
        // and the system's link preview, which loads the whole page (seconds) but also brings the picture
        // and icon. The first title swaps the link for the card; the second finds it gone and does nothing.
        let apply: @MainActor (String) -> Void = { [weak self] title in self?.cardTitled(title, url, probe, range, text, note, isSong) }
        Task { @MainActor in
            if let title = await Self.quickTitle(url) { apply(title) }
        }
        LinkPreviews.shared.fetch(url, key: probe.cacheKey) { preview in
            MainActor.assumeIsolated { apply(preview.title ?? "") }
        }
    }

    private func cardTitled(_ raw: String, _ url: URL, _ probe: WebCard, _ range: NSRange, _ text: String, _ note: String, _ isSong: Bool) {
        let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        if isSong {
            let parts = WebCard.songParts(fromPageTitle: title)
            if let song = Song(link: url, title: parts.title, artist: parts.artist) {
                swapLink(range, text: text, note: note, for: DocumentCodec.songString(song, attributes: styler.baseAttributes))
            }
            return
        }
        Task { @MainActor [weak self] in
            // YouTube's page title has no channel (and is sometimes only the channel); its oEmbed has both.
            let info = probe.isYouTube ? await Self.youTubeInfo(url) : nil
            guard let self else { return }
            let web = WebCard(kind: .link, title: info?.title ?? title, subtitle: info?.channel ?? WebCard.site(of: url), url: url)
            self.swapLink(range, text: text, note: note, for: DocumentCodec.webString(web, attributes: self.styler.baseAttributes))
        }
    }

    /// A page's title from the start of its HTML (og:title, twitter:title or <title>), or nil within ~2.5 s.
    nonisolated static func quickTitle(_ url: URL) async -> String? {
        var req = URLRequest(url: url, timeoutInterval: 2.5)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("text/html", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              (http.mimeType ?? "text/html").contains("html") else { return nil }
        let html = String(decoding: data.prefix(400_000), as: UTF8.self)
        let patterns = [
            #"<meta[^>]+property=["']og:title["'][^>]*content=["']([^"']+)["']"#,
            #"<meta[^>]+content=["']([^"']+)["'][^>]*property=["']og:title["']"#,
            #"<meta[^>]+name=["']twitter:title["'][^>]*content=["']([^"']+)["']"#,
            #"<title[^>]*>([^<]+)</title>"#,
        ]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]),
                  let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let r = Range(m.range(at: 1), in: html) else { continue }
            let title = decodeEntities(String(html[r])).trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { return title }
        }
        return nil
    }

    nonisolated private static func decodeEntities(_ s: String) -> String {
        var out = s
        for (a, b) in [("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " ")] {
            out = out.replacingOccurrences(of: a, with: b)
        }
        guard let re = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") else { return out }
        for m in re.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed() {
            guard let all = Range(m.range, in: out), let hex = Range(m.range(at: 1), in: out), let num = Range(m.range(at: 2), in: out),
                  let v = UInt32(out[num], radix: out[hex].isEmpty ? 10 : 16), let u = Unicode.Scalar(v) else { continue }
            out.replaceSubrange(all, with: String(Character(u)))
        }
        return out
    }

    /// Only if the pasted link is still there, alone on its line, in the same note.
    private func swapLink(_ range: NSRange, text: String, note: String, for card: NSAttributedString) {
        guard entry.name == note else { return }
        let ns = textView.string as NSString
        guard NSMaxRange(range) <= ns.length, ns.substring(with: range) == text,
              ns.substring(with: ns.lineRange(for: range)).trimmingCharacters(in: .whitespacesAndNewlines) == text else { return }
        let out = NSMutableAttributedString(attributedString: card)
        if NSMaxRange(range) == ns.length { out.append(NSAttributedString(string: "\n", attributes: styler.baseAttributes)) }
        let caret = textView.selectedRange()
        textView.replace(range, with: out, selectAfter: false)
        if caret.location >= NSMaxRange(range) {
            let moved = caret.location - range.length + out.length
            textView.setSelectedRange(NSRange(location: min(moved, (textView.string as NSString).length), length: 0))
        }
        // The swap comes from a network callback, not a keystroke: lay out and draw the card now,
        // instead of when the next key is typed.
        if let lm = textView.layoutManager, let tc = textView.textContainer {
            lm.invalidateLayout(forCharacterRange: NSRange(location: range.location, length: out.length), actualCharacterRange: nil)
            lm.ensureLayout(for: tc)
        }
        updatePadding()   // moves the backlinks/similar line under the card too
        textView.needsDisplay = true
        textView.displayIfNeeded()
    }

    private static func youTubeInfo(_ url: URL) async -> (title: String?, channel: String?, thumbnail: URL?)? {
        var c = URLComponents(string: "https://www.youtube.com/oembed")!
        c.queryItems = [URLQueryItem(name: "url", value: url.absoluteString), URLQueryItem(name: "format", value: "json")]
        guard let (data, response) = try? await URLSession.shared.data(from: c.url!),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (title?.isEmpty == false ? title : nil, json["author_name"] as? String, (json["thumbnail_url"] as? String).flatMap(URL.init(string:)))
    }

    /// Puts a place banner on its own line at the caret.
    func insertPlace(_ place: Place) { insertCard(DocumentCodec.placeString(place, attributes: styler.baseAttributes)) }

    private func insertCard(_ card: NSAttributedString) {
        let ns = textView.string as NSString
        let at = textView.selectedRange()
        let out = NSMutableAttributedString()
        // Inline: the card goes in like a word, right at the caret, and typing carries on beside it.
        let inline = Settings.cardLayout == "inline"
        if !inline, at.location > 0, ns.character(at: at.location - 1) != 10 {
            out.append(NSAttributedString(string: "\n", attributes: styler.baseAttributes))
        }
        out.append(card)
        // Inline: a space after it, so the next word doesn't touch the card.
        out.append(NSAttributedString(string: inline ? " " : "\n", attributes: styler.baseAttributes))
        textView.replace(at, with: out)
        if Settings.typewriter { centerCaret(animated: true) }
    }

    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        if let storage = textView.textStorage,
           let i = [charIndex, charIndex - 1].first(where: { $0 >= 0 && $0 < storage.length && storage.attribute(.attachment, at: $0, effectiveRange: nil) is GalleryAttachment }) {
            let m = NSMenu()
            let split = NSMenuItem(title: "Show Photos One by One", action: #selector(splitGallery(_:)), keyEquivalent: "")
            split.representedObject = i
            split.target = self
            m.addItem(split)
            if pictureAbove(i) != nil {
                let join = NSMenuItem(title: "Add to the Photos Above", action: #selector(joinGalleryAbove(_:)), keyEquivalent: "")
                join.representedObject = i
                join.target = self
                m.addItem(join)
            }
            return m
        }
        guard let (attachment, index) = attachment(near: charIndex) else { return menu }
        let m = NSMenu()
        let open = NSMenuItem(title: "Quick Look", action: #selector(quickLookAttachment(_:)), keyEquivalent: "")
        open.representedObject = attachment.name
        open.target = self
        m.addItem(open)
        let reveal = NSMenuItem(title: "Show in Finder", action: #selector(revealAttachment(_:)), keyEquivalent: "")
        reveal.representedObject = attachment.name
        reveal.target = self
        m.addItem(reveal)
        if pictureNames(at: index) != nil, pictureAbove(index) != nil {
            m.addItem(.separator())
            let join = NSMenuItem(title: "Add to the Photos Above", action: #selector(joinGalleryAbove(_:)), keyEquivalent: "")
            join.representedObject = index
            join.target = self
            m.addItem(join)
        }
        if attachment.attachmentCell is ImageAttachmentCell {
            m.addItem(.separator())
            for (title, width) in [("Small", 240), ("Medium", 400), ("Full Width", 0)] {
                let item = NSMenuItem(title: title, action: #selector(setAttachmentWidth(_:)), keyEquivalent: "")
                item.tag = width
                item.representedObject = index
                item.target = self
                item.state = (attachment.width.map(Int.init) ?? 0) == width ? .on : .off
                m.addItem(item)
            }
        }
        return m
    }

    // MARK: Attachments

    private func attachment(near index: Int) -> (UnspoolAttachment, Int)? {
        guard let storage = textView.textStorage else { return nil }
        for i in [index, index - 1] where i >= 0 && i < storage.length {
            if let a = storage.attribute(.attachment, at: i, effectiveRange: nil) as? UnspoolAttachment { return (a, i) }
        }
        return nil
    }

    @objc private func quickLookAttachment(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String { host?.quickLook(vault.attachmentURL(named: name)) }
    }

    @objc private func revealAttachment(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String {
            NSWorkspace.shared.activateFileViewerSelecting([vault.attachmentURL(named: name)])
        }
    }

    @objc private func setAttachmentWidth(_ sender: NSMenuItem) {
        guard let index = sender.representedObject as? Int, let storage = textView.textStorage,
              let a = storage.attribute(.attachment, at: index, effectiveRange: nil) as? UnspoolAttachment else { return }
        a.width = sender.tag > 0 ? CGFloat(sender.tag) : nil
        let r = NSRange(location: index, length: 1)
        storage.edited(.editedAttributes, range: r, changeInLength: 0)
        textView.layoutManager?.invalidateLayout(forCharacterRange: r, actualCharacterRange: nil)
        dirty = true
        scheduleSave()
    }

    /// Paste or drop: files are copied into attachments/, bitmaps saved as PNG/JPEG,
    /// markdown containing `![[embeds]]` becomes inline attachments.
    func importPasteboard(_ pb: NSPasteboard, at index: Int) -> Bool {
        var names: [String] = []
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            for url in urls {
                do { names.append(try vault.importAttachment(from: url)) } catch { NSSound.beep() }
            }
        } else if let text = pb.string(forType: .string), text.contains("![[") {
            let attributed = DocumentCodec.attributed(fromMarkdown: text, vault: vault, attributes: styler.baseAttributes)
            textView.replace(textView.selectedRange(), with: attributed)
            return true
        } else if pb.types?.first == .pdf, let pdf = pb.data(forType: .pdf) {
            // Continuity Camera's Scan Documents (and PDFs copied from Preview).
            do { names.append(try vault.writeAttachment(pdf, preferredName: "Scan \(Self.stamp()).pdf")) } catch { NSSound.beep() }
        } else if pb.availableType(from: [.init("com.apple.drawing")]) != nil, let (data, _) = Self.imageData(from: pb) {
            // Continuity Camera's Add Sketch: ink on a see-through page. Its strokes come along, so it
            // is kept like a handwriting page (picture + .drawing) and drawn in the note's light or
            // dark look. Without readable strokes, it goes on white paper so dark ink still shows.
            let drawing = pb.data(forType: .init("com.apple.drawing")).flatMap { try? PKDrawing(data: $0) }
            do {
                if let drawing, !drawing.strokes.isEmpty {
                    names.append(try saveSketch(drawing, fallback: data))
                } else {
                    names.append(try vault.writeAttachment(Self.onWhite(data) ?? data, preferredName: "Sketch \(Self.stamp()).png"))
                }
            } catch { NSSound.beep() }
        } else if Self.isImageFirst(pb), let (data, ext) = Self.imageData(from: pb) {
            let stamp = Self.stamp()
            do { names.append(try vault.writeAttachment(data, preferredName: "\(entry.name) \(stamp).\(ext)")) } catch { NSSound.beep() }
        } else {
            return false
        }
        guard !names.isEmpty else { return true }
        insertAttachments(names, at: index)
        return true
    }

    /// Inserts `text` as its own line at the caret.
    func insertLine(_ text: String) {
        guard let storage = textView.textStorage else { return }
        let ns = storage.string as NSString
        let sel = textView.selectedRange()
        var s = text
        if sel.location > 0, ns.character(at: sel.location - 1) != 10 { s = "\n" + s }
        if NSMaxRange(sel) < ns.length, ns.character(at: NSMaxRange(sel)) != 10 { s += "\n" }
        textView.replace(sel, with: NSAttributedString(string: s, attributes: styler.baseAttributes))
        view.window?.makeFirstResponder(textView)
    }

    /// Copies a Photos item into attachments/ as a JPEG and embeds it at the caret.
    func insertPhoto(_ asset: PHAsset) {
        let at = textView.selectedRange().location
        let date = asset.creationDate ?? Date()
        let name = "Photo " + date.formatted(.iso8601.year().month().day().dateSeparator(.dash)) + " "
            + date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)).replacingOccurrences(of: ":", with: "")
        if asset.mediaType == .video {
            flash("Adding video…")
            PhotoSource.video(asset) { [weak self] url in
                guard let self else { return }
                defer { if let url { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
                guard let url else { self.flash("Couldn't add that video"); return }
                let named = url.deletingLastPathComponent().appendingPathComponent(name.replacingOccurrences(of: "Photo ", with: "Video ") + ".mov")
                try? FileManager.default.moveItem(at: url, to: named)
                guard let saved = try? self.vault.importAttachment(from: named) else { self.flash("Couldn't add that video"); return }
                self.insertAttachments([saved], at: at)
            }
            return
        }
        flash("Adding photo…")
        PhotoSource.jpeg(asset) { [weak self] data in
            guard let self else { return }
            guard let data, let saved = try? self.vault.writeAttachment(data, preferredName: name + ".jpg") else {
                self.flash("Couldn't add that photo")
                return
            }
            self.insertAttachments([saved], at: at)
        }
    }

    func insertAttachments(_ names: [String], at index: Int) {
        guard let storage = textView.textStorage else { return }
        let ns = storage.string as NSString
        let at = min(index, ns.length)
        let out = NSMutableAttributedString()
        let base = styler.baseAttributes
        // Each attachment sits on its own line so it can be centered; inline, they go in at the
        // caret like words and the caret stays right after them.
        let inline = Settings.cardLayout == "inline"
        var range = at == textView.selectedRange().location ? textView.selectedRange() : NSRange(location: at, length: 0)
        // Pictures added one after another go together as a gallery: several at once, or more
        // added on the empty line right under a picture (right-click › Show Photos One by One undoes it).
        func isPicture(_ name: String) -> Bool {
            AttachmentCells.imageExtensions.contains((name as NSString).pathExtension.lowercased()) && !HandwritingPage.isPage(vault.attachmentURL(named: name))
        }
        var groups: [[String]] = []
        for name in names {
            if isPicture(name), let last = groups.last, last.allSatisfy(isPicture) { groups[groups.count - 1].append(name) } else { groups.append([name]) }
        }
        var joined = false
        if !inline, let first = groups.first, first.allSatisfy(isPicture), range.length == 0,
           at == ns.length || ns.character(at: at) == 10, at >= 2, ns.character(at: at - 1) == 10,
           let above = pictureNames(at: at - 2), at - 2 == 0 || ns.character(at: at - 3) == 10 {
            groups[0] = above + first
            range = NSRange(location: at - 2, length: 1)
            joined = true
        }
        if !inline, !joined, at > 0, ns.character(at: at - 1) != 10 { out.append(NSAttributedString(string: "\n", attributes: base)) }
        for (i, group) in groups.enumerated() {
            if i > 0 { out.append(NSAttributedString(string: inline ? " " : "\n", attributes: base)) }
            if group.count > 1 {
                out.append(pictures(group))
            } else {
                out.append(DocumentCodec.attachmentString(name: group[0], width: nil, vault: vault, attributes: base))
            }
        }
        if !joined { out.append(NSAttributedString(string: inline ? " " : "\n", attributes: base)) }
        textView.replace(range, with: out)
        if joined { textView.setSelectedRange(NSRange(location: range.location + out.length + 1, length: 0)) }
        view.window?.makeFirstResponder(textView)
    }

    /// An image, unless the clipboard also holds real text: Word, Pages and Notes add a picture
    /// of copied text, and that should paste as text. A browser's "Copy Image" adds only the
    /// image's address, which doesn't count.
    private static func isImageFirst(_ pb: NSPasteboard) -> Bool {
        guard let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return true }
        return !text.contains(where: \.isWhitespace) && text.contains("://")
    }

    private static func imageData(from pb: NSPasteboard) -> (Data, String)? {
        if let png = pb.data(forType: .png) { return (png, "png") }
        if let jpeg = pb.data(forType: NSPasteboard.PasteboardType("public.jpeg")) { return (jpeg, "jpg") }
        if let heic = pb.data(forType: NSPasteboard.PasteboardType("public.heic")) { return (heic, "heic") }
        guard let tiff = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff) else { return nil }
        if let png = rep.representation(using: .png, properties: [:]), png.count < 3_000_000 { return (png, "png") }
        if let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) { return (jpeg, "jpg") }
        return nil
    }

    /// A sketch saved like a handwriting page: its strokes moved to a page just around them (the
    /// .drawing), and the picture redrawn from them at 2× so the two line up.
    private func saveSketch(_ drawing: PKDrawing, fallback: Data) throws -> String {
        let margin: CGFloat = 12
        let b = drawing.bounds
        let moved = drawing.transformed(using: CGAffineTransform(translationX: margin - b.minX, y: margin - b.minY))
        let page = CGSize(width: ceil(b.width + margin * 2), height: ceil(b.height + margin * 2))
        let name = try vault.writeAttachment(fallback, preferredName: "Sketch \(Self.stamp()).png")
        let url = vault.attachmentURL(named: name)
        try moved.dataRepresentation().write(to: HandwritingPage.drawingURL(for: url))
        if let ink = HandwritingPage.ink(for: url, pageSize: page, width: page.width, scale: 2, dark: false),
           let png = NSBitmapImageRep(cgImage: ink).representation(using: .png, properties: [:]) {
            try png.write(to: url)
        }
        return name
    }

    /// The picture flattened onto white, as a PNG.
    private static func onWhite(_ data: Data) -> Data? {
        guard let src = NSBitmapImageRep(data: data), let cg = src.cgImage else { return nil }
        let w = cg.width, h = cg.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:])
    }

    private static func stamp() -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        return String(format: "%04d-%02d-%02d %02d%02d%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }

    // MARK: Focus timer

    func toggleTimer() {
        if isTimerRunning {
            timer?.invalidate()
            timer = nil
            bar.setVisible(true)
        } else {
            if remaining <= 0 { remaining = Settings.timerMinutes * 60 }
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
            if !mouseInBar { bar.setVisible(false) }
        }
        updateTimerLabel()
        view.window?.makeFirstResponder(textView)
    }

    func resetTimer() {
        timer?.invalidate()
        timer = nil
        remaining = Settings.timerMinutes * 60
        updateTimerLabel()
        bar.setVisible(true)
    }

    func adjustTimer(by minutes: Int) {
        guard !isTimerRunning else { return }
        Settings.timerMinutes = min(45, max(1, Settings.timerMinutes + minutes))
        remaining = Settings.timerMinutes * 60
        updateTimerLabel()
    }

    private func tick() {
        remaining -= 1
        if remaining <= 0 {
            timer?.invalidate()
            timer = nil
            remaining = 0
            bar.setVisible(true)
            NSSound(named: "Glass")?.play()
            flash("Time's up. Nice work.")
        }
        updateTimerLabel()
    }

    func updateTimerLabel() {
        let r = max(0, remaining)
        bar.timerButton.label = String(format: "%d:%02d", r / 60, r % 60)
        bar.timerButton.isCurrent = isTimerRunning
    }
}

/// A plain view that fills itself with a (dynamic) color. With `arrowCursor`, the mouse
/// shows the normal arrow over it (the I-beam belongs only over text).
final class BackgroundView: NSView {
    var color: NSColor = .clear { didSet { needsDisplay = true } }
    var arrowCursor = false
    override func resetCursorRects() { if arrowCursor { addCursorRect(bounds, cursor: .arrow) } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = color.cgColor }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

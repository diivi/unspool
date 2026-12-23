import UnspoolCore
import PencilKit
import QuickLook
import UIKit

/// One open entry: a plain-text markdown page with live styling, saved a second after you stop
/// typing (and when you leave). A new entry's file appears with its first character.
@MainActor
final class EditorController: UIViewController, UITextViewDelegate, UIGestureRecognizerDelegate {
    private static let placeholders = [
        "Begin writing", "Pick a thought and go", "Start typing", "What's on your mind",
        "Just start", "Type your first thought", "Start with one sentence", "Just say it",
    ]

    let store: Store
    let model: EditorModel
    let storage = NSTextStorage()
    private let layout = UnspoolLayoutManager()
    private let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    private(set) var textView: UnspoolTextView!
    let styler = MarkdownStyler()
    private let hider = MarkupHider()
    private let placeholder = UILabel()
    let footer = FooterView()
    let bar = AccessoryBar()
    private var saveWork: DispatchWorkItem?
    private(set) var dirty = false
    private var front: Frontmatter?
    private var baselineWords = 0
    /// The file's text when last read or written: what another device's edit is compared with.
    private var savedBody = ""
    private let started = Date()
    private let watchID = UUID()
    private var sizeObservation: NSKeyValueObservation?
    var completion: Completion?
    private var quickLookURL: URL?

    init(store: Store, model: EditorModel) {
        self.store = store
        self.model = model
        super.init(nibName: nil, bundle: nil)
        model.controller = self
    }

    required init?(coder: NSCoder) { fatalError() }

    var vault: Vault { store.vault! }

    // MARK: Setup

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.delegate = hider
        layout.allowsNonContiguousLayout = true
        container.widthTracksTextView = true
        storage.delegate = styler
        hider.enabled = Settings.liveMarkdown
        styler.liveMarkdown = Settings.liveMarkdown

        let tv = UnspoolTextView(frame: view.bounds, textContainer: container)
        textView = tv
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.delegate = self
        tv.backgroundColor = Theme.background
        tv.textColor = Theme.text
        tv.alwaysBounceVertical = true
        tv.keyboardDismissMode = .interactive
        tv.smartDashesType = .no
        tv.typingAttributes = styler.baseAttributes
        tv.caretFont = { [weak self] in self?.styler.baseFont ?? .systemFont(ofSize: 17) }
        tv.inputAccessoryView = bar
        tv.onPasteImages = { [weak self] images in self?.insertImages(images) ?? false }
        // Return on a list line continues the list; on an empty item it ends it.
        tv.onReturn = { [weak self] in guard let self else { return false }; return self.continueList(at: self.textView.selectedRange.location) }
        view.addSubview(tv)
        NSLayoutConstraint.activate([
            tv.topAnchor.constraint(equalTo: view.topAnchor),
            tv.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tv.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tv.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        placeholder.text = Self.placeholders.randomElement()
        placeholder.textColor = Theme.placeholder
        placeholder.font = styler.baseFont
        tv.addSubview(placeholder)

        tv.addSubview(footer)
        footer.onOpen = { [weak self] url in self?.model.open(.entry(url)) }
        sizeObservation = tv.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.layoutFooter() }
        }

        bar.editor = self
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        tv.addGestureRecognizer(tap)

        store.onFilesChanged[watchID] = { [weak self] in self?.filesChanged() }
        NotificationCenter.default.addObserver(self, selector: #selector(coverLoaded), name: CoverStore.loaded, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(willResign), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: UserDefaults.didChangeNotification, object: nil)
        load()
    }

    deinit {
        MainActor.assumeIsolated { _ = store.onFilesChanged.removeValue(forKey: watchID) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // A readable column on iPad; edge to edge (with margins) on iPhone.
        let side = max(20, (view.bounds.width - 680) / 2)
        let inset = UIEdgeInsets(top: 12, left: side, bottom: 32, right: side)
        if textView.textContainerInset != inset { textView.textContainerInset = inset }
        let pad = container.lineFragmentPadding
        placeholder.frame = CGRect(x: side + pad, y: inset.top, width: view.bounds.width - side * 2, height: ceil(styler.baseFont.lineHeight))
        layoutFooter()
        placeInk()
        updateRemoveButtons()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        EditorModel.current = model
        // A fresh or empty page: ready to type.
        if storage.length == 0 || model.focusOnOpen {
            model.focusOnOpen = false
            textView.becomeFirstResponder()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        finishInk()
        saveNow()
    }

    @objc private func willResign() {
        finishInk()
        saveNow()
    }

    /// Font, size or live markdown changed in Settings: restyle in place.
    @objc private func settingsChanged() {
        let font = Theme.editorFont()
        guard font != styler.baseFont || styler.liveMarkdown != Settings.liveMarkdown else { return }
        styler.setFont(font)
        styler.liveMarkdown = Settings.liveMarkdown
        hider.setEnabled(Settings.liveMarkdown, in: textView)
        placeholder.font = font
        textView.typingAttributes = styler.baseAttributes
        styler.styleAll(storage)
        layout.invalidateLayout(forCharacterRange: NSRange(location: 0, length: storage.length), actualCharacterRange: nil)
        view.setNeedsLayout()
    }

    // MARK: Load

    private func load() {
        if let url = model.url, let (front, body) = try? store.load(url) {
            self.front = front
            baselineWords = TextStats.bodyWordCount(body)
            savedBody = body
            model.created = front?.created ?? store.entry(at: url)?.created
            setBody(body)
        } else {
            model.created = started
        }
        textView.selectedRange = NSRange(location: model.url == nil ? 0 : storage.length, length: 0)
        hider.reveal(selection: textView.selectedRange, in: textView)
        refreshChrome()
    }

    private func setBody(_ body: String) {
        let attributed = DocumentCodec.attributed(fromMarkdown: body, vault: vault, attributes: styler.baseAttributes)
        storage.beginEditing()
        storage.setAttributedString(attributed)
        styler.styleAll(storage)
        storage.endEditing()
    }

    /// Another device (or app) changed files. Reload this one if it changed and nothing is unsaved;
    /// also redraw attachments that have finished downloading.
    private func filesChanged() {
        refreshFooter()
        guard !dirty, let url = model.url else { return }
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let (front, body) = try? store.load(url) else { return }
        let missingNowHere = hasAttachments { ($0 as? FileAttachment).map { !$0.exists && FileManager.default.fileExists(atPath: $0.url.path) } ?? false }
        if body == markdown(), !missingNowHere { self.front = front; savedBody = body; return }
        self.front = front
        baselineWords = TextStats.bodyWordCount(body)
        savedBody = body
        replaceBody(body)
        refreshChrome()
    }

    /// Shows a newer text of the open note, with the caret where it was.
    private func replaceBody(_ body: String) {
        let old = storage.string
        let caret = textView.selectedRange.location
        setBody(body)
        textView.selectedRange = NSRange(location: TextMerge.caret(caret, from: old, to: storage.string), length: 0)
    }

    private func hasAttachments(where test: (NSTextAttachment) -> Bool) -> Bool {
        var found = false
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { v, _, stop in
            if let a = v as? NSTextAttachment, test(a) { found = true; stop.pointee = true }
        }
        return found
    }

    @objc private func coverLoaded() {
        layout.invalidateDisplay(forCharacterRange: NSRange(location: 0, length: storage.length))
    }

    func markdown() -> String { DocumentCodec.markdown(from: storage) }

    // MARK: Typing

    func textViewDidChange(_ textView: UITextView) { textDidChange() }

    func textDidChange() {
        dirty = true
        scheduleSave()
        placeholder.isHidden = storage.length > 0
        model.words = TextStats.bodyWordCount(textView.text)
        updateCompletion()
        updateRemoveButtons()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        hider.reveal(selection: textView.selectedRange, in: textView)
        updateCompletion()
    }


    private func scheduleSave() {
        saveWork?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: item)
    }

    func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        guard dirty, store.vault != nil else { return }
        let body = markdown()
        if model.url == nil {
            // The file appears with the first real character.
            if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { dirty = false; return }
            if vault.isNameTaken(model.name) { model.name = vault.uniqueName(model.name) }
            model.url = vault.url(forName: model.name, kind: model.kind)
            if front == nil { front = Frontmatter(created: Date(timeIntervalSince1970: floor(started.timeIntervalSince1970))) }
        }
        do {
            // Another device's edit may have arrived while this one was being typed: keep both.
            let (merged, header) = Vault.reconcile(body: body, front: front, base: savedBody, onDisk: try? store.load(model.url!))
            let (meta, newFront) = try store.save(url: model.url!, kind: model.kind, body: merged, front: header)
            front = newFront
            dirty = false
            // Only the words written here count for this device.
            if model.kind == .journal { store.activity?.add(words: TextStats.bodyWordCount(body) - baselineWords) }
            baselineWords = meta.wordCount
            savedBody = Vault.trimmingTrailingSpaces(merged)
            if savedBody != Vault.trimmingTrailingSpaces(body) { textView.unmarkText(); replaceBody(savedBody) }
            store.indexDidChange()
            refreshChrome()
        } catch {
            model.flash("Couldn't save: \(error.localizedDescription)")
        }
    }

    func refreshChrome() {
        placeholder.isHidden = storage.length > 0
        model.words = TextStats.bodyWordCount(textView.text)
        refreshFooter()
    }

    // MARK: Rename & delete

    /// Renames the file and rewrites [[links]] to it in other notes. False (and a message) if taken.
    @discardableResult
    func rename(to raw: String) -> Bool {
        let name = Vault.sanitize(raw)
        guard !name.isEmpty else { return false }
        guard let url = model.url, let meta = vault.entry(at: url) else {
            // Not written yet: just the name it will get.
            if vault.isNameTaken(name) { model.flash(VaultError.nameTaken(name).localizedDescription); return false }
            model.name = name
            return true
        }
        saveNow()
        do {
            let (renamed, _) = try vault.rename(meta, to: name)
            model.url = renamed.url
            model.name = renamed.name
            store.indexDidChange()
            return true
        } catch {
            model.flash(error.localizedDescription)
            return false
        }
    }

    func delete() {
        saveWork?.cancel()
        dirty = false
        guard let url = model.url, let meta = vault.entry(at: url) else { return }
        do { try store.trash(meta) } catch { model.flash("Couldn't delete: \(error.localizedDescription)") }
    }

    // MARK: Inserting

    /// Puts markdown on its own line(s) at the caret: songs and images become cards.
    func insertBlock(_ markdown: String) {
        let at = textView.selectedRange
        let ns = storage.string as NSString
        var text = markdown
        if at.location > 0, ns.character(at: at.location - 1) != 10 { text = "\n" + text }
        if NSMaxRange(at) >= ns.length || ns.character(at: NSMaxRange(at)) != 10 { text += "\n" }
        let attributed = DocumentCodec.attributed(fromMarkdown: text, vault: vault, attributes: styler.baseAttributes)
        replace(at, with: attributed)
    }

    /// Plain text at the caret, as typed.
    func insertInline(_ text: String) {
        let r = textView.selectedRange
        replace(r, with: NSAttributedString(string: text, attributes: styler.baseAttributes))
    }

    /// Edits through the text view (one undo step). Attachments can't go through it, so those
    /// edits change the text directly with their own undo.
    func replace(_ range: NSRange, with attributed: NSAttributedString, select: NSRange? = nil) {
        func hasAttachment(_ s: NSAttributedString, _ r: NSRange) -> Bool {
            var found = false
            s.enumerateAttribute(.attachment, in: r) { v, _, stop in if v != nil { found = true; stop.pointee = true } }
            return found
        }
        if !hasAttachment(storage, range), !hasAttachment(attributed, NSRange(location: 0, length: attributed.length)),
           let tr = textView.textRange(range) {
            textView.replace(tr, withText: attributed.string)
        } else {
            let old = storage.attributedSubstring(from: range)
            storage.replaceCharacters(in: range, with: attributed)
            let inserted = NSRange(location: range.location, length: attributed.length)
            let undo = textView.undoManager
            undo?.removeAllActions()
            undo?.registerUndo(withTarget: self) { $0.replace(inserted, with: old) }
            textView.selectedRange = NSRange(location: NSMaxRange(inserted), length: 0)
            textDidChange()
            textView.scrollRangeToVisible(textView.selectedRange)
        }
        if let select { textView.selectedRange = select }
    }

    /// Saves pasted or picked images into attachments/ and embeds them.
    @discardableResult
    func insertImages(_ images: [UIImage]) -> Bool {
        var lines: [String] = []
        for image in images {
            let heic = image.heicData()
            guard let data = heic ?? image.jpegData(compressionQuality: 0.85) else { continue }
            if let name = saveAttachment(data, ext: heic != nil ? "heic" : "jpg") { lines.append("![[\(name)]]") }
        }
        guard !lines.isEmpty else { return false }
        insertBlock(lines.joined(separator: "\n"))
        return true
    }

    /// "<entry name> 2026-12-04 091522.heic" in attachments/.
    func saveAttachment(_ data: Data, ext: String, label: String? = nil) -> String? {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        let stamp = String(format: "%04d-%02d-%02d %02d%02d%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
        do {
            return try vault.writeAttachment(data, preferredName: "\(label ?? model.name) \(stamp).\(ext)")
        } catch {
            model.flash("Couldn't save the file: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: Handwriting

    /// The page being written on, if any.
    private(set) var ink: InkSession?

    /// + › Handwriting: a fresh page at the caret, ready to write on.
    func writeByHand() {
        finishInk()
        // The width cards and pictures get (see their attachmentBounds).
        let width = floor(container.size.width - 4)
        guard width > 40, let png = Handwriting.png(PKDrawing(), size: CGSize(width: width, height: Handwriting.newHeight)),
              let name = saveAttachment(png, ext: "png", label: "Handwriting") else { return }
        let url = vault.attachmentURL(named: name)
        do {
            try PKDrawing().dataRepresentation().write(to: Handwriting.drawingURL(for: url), options: .atomic)
        } catch {
            model.flash("Couldn't make the page: \(error.localizedDescription)")
            return
        }
        insertBlock("![[\(name)]]")
        guard let page = attachment(where: { ($0 as? ImageAttachment)?.url == url }) as? ImageAttachment else { return }
        startInk(on: page, isNew: true)
    }

    /// Writes on `page` where it is: a canvas over it, with the Pencil's tools. Keyboard away.
    func startInk(on page: ImageAttachment, isNew: Bool = false) {
        if ink?.page === page { return }
        finishInk()
        textView.resignFirstResponder()
        let session = InkSession(page: page, isNew: isNew)
        session.onGrow = { [weak self] in self?.relayoutInk() }
        ink = session
        // Over the text view rather than in it, so its taps and selection never reach the canvas.
        view.addSubview(session.canvas)
        relayoutInk()
        session.begin()
        model.inking = true
        updateRemoveButtons()
        if let rect = rect(of: page) {
            textView.scrollRectToVisible(rect.insetBy(dx: 0, dy: -24), animated: true)
        }
    }

    /// Done writing: saves the page (its picture ends just below the last line) and puts the
    /// picker away. A new page nobody wrote on is taken out again.
    func finishInk() {
        guard let session = ink else { return }
        ink = nil
        model.inking = false
        let drawing = session.end()
        let page = session.page
        let range = self.range(of: page)
        if drawing.strokes.isEmpty, session.isNew {
            if let range { removeCard(at: range.location) }
            try? FileManager.default.removeItem(at: page.url)
            try? FileManager.default.removeItem(at: Handwriting.drawingURL(for: page.url))
            return
        }
        let size = CGSize(width: session.pageWidth, height: Handwriting.height(for: drawing))
        if session.changed || size != page.pointSize {
            guard let png = Handwriting.png(drawing, size: size) else { return }
            do {
                try png.write(to: page.url, options: .atomic)
                try drawing.dataRepresentation().write(to: Handwriting.drawingURL(for: page.url), options: .atomic)
            } catch {
                model.flash("Couldn't save the page: \(error.localizedDescription)")
            }
        }
        // A fresh attachment reads the new picture and size; the note's text stays the same.
        guard let range else { return }
        if let fresh = ImageAttachment(name: page.name, width: page.width, url: page.url) {
            storage.addAttribute(.attachment, value: fresh, range: range)
        } else {
            layout.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        }
        updateRemoveButtons()
    }

    /// The page changed height: the text below moves and the canvas follows.
    private func relayoutInk() {
        guard let session = ink, let range = range(of: session.page) else { return }
        layout.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        layout.invalidateDisplay(forCharacterRange: range)
        layout.ensureLayout(for: container)
        textView.setNeedsLayout()
        placeInk()
    }

    private func placeInk() {
        guard let session = ink, let page = rect(of: session.page) else { return }
        session.place(in: textView.convert(page.insetBy(dx: 0, dy: ImageAttachment.padding), to: view))
    }

    private func attachment(where test: (NSTextAttachment) -> Bool) -> NSTextAttachment? {
        var found: NSTextAttachment?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, stop in
            if let a = value as? NSTextAttachment, test(a) { found = a; stop.pointee = true }
        }
        return found
    }

    private func range(of attachment: NSTextAttachment) -> NSRange? {
        var found: NSRange?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if (value as AnyObject) === attachment { found = range; stop.pointee = true }
        }
        return found
    }

    /// Where an attachment is drawn, in the text view's coordinates.
    private func rect(of attachment: NSTextAttachment) -> CGRect? {
        range(of: attachment).map { rect(ofCharacterAt: $0.location) }
    }

    private func rect(ofCharacterAt index: Int) -> CGRect {
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        rect.origin.x += textView.textContainerInset.left
        rect.origin.y += textView.textContainerInset.top
        return rect
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        placeInk()
        updateRemoveButtons()
    }

    // MARK: ✕ on cards

    private var removeButtons: [UIButton] = []

    /// Journal's small ✕ on each song card, place, picture, page and file, while you're writing
    /// in the note (hidden while just reading). Only the cards on screen get one.
    func updateRemoveButtons() {
        var used = 0
        if textView.isFirstResponder, ink == nil, storage.length > 0 {
            var visible = textView.bounds
            visible.origin.x -= textView.textContainerInset.left
            visible.origin.y -= textView.textContainerInset.top
            let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
            let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            storage.enumerateAttribute(.attachment, in: chars) { value, range, _ in
                let inset: CGFloat
                switch value {
                case is SongAttachment: inset = Cards.songMargin
                case is PlaceAttachment: inset = Cards.placeMargin
                case is ImageAttachment: inset = ImageAttachment.padding
                case is FileAttachment: inset = 8.5
                default: return
                }
                let card = rect(ofCharacterAt: range.location).insetBy(dx: 0, dy: inset)
                let button = removeButton(used)
                used += 1
                let d: CGFloat = 28
                let slim = card.height < 48
                button.frame = CGRect(x: card.maxX - (slim ? 6 : 8) - d, y: slim ? card.midY - d / 2 : card.minY + 8, width: d, height: d)
                button.tag = range.location
                button.isHidden = false
            }
        }
        for b in removeButtons.dropFirst(used) where !b.isHidden { b.isHidden = true }
    }

    private func removeButton(_ i: Int) -> UIButton {
        if i < removeButtons.count { return removeButtons[i] }
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
            .applying(UIImage.SymbolConfiguration(paletteColors: [UIColor.white.withAlphaComponent(0.92), UIColor.black.withAlphaComponent(0.38)])))
        config.contentInsets = .zero
        let b = UIButton(configuration: config, primaryAction: UIAction { [weak self] action in
            guard let index = (action.sender as? UIView)?.tag else { return }
            self?.removeCard(at: index)
        })
        b.accessibilityLabel = "Remove"
        b.isHidden = true
        textView.addSubview(b)
        removeButtons.append(b)
        return b
    }

    /// Takes a card (and its line) out of the note; undo brings it back. A picture's file stays
    /// in attachments/.
    func removeCard(at index: Int) {
        let ns = storage.string as NSString
        guard index < ns.length, storage.attribute(.attachment, at: index, effectiveRange: nil) != nil else { return }
        var range = NSRange(location: index, length: 1)
        if NSMaxRange(range) < ns.length, ns.character(at: NSMaxRange(range)) == 10 {
            range.length += 1
        } else if range.location > 0, ns.character(at: range.location - 1) == 10 {
            range.location -= 1
            range.length += 1
        }
        replace(range, with: NSAttributedString(string: "", attributes: styler.baseAttributes),
                select: NSRange(location: range.location, length: 0))
        updateRemoveButtons()
    }

    /// Typing again ends the page being written on. (Not in textViewShouldBeginEditing: UIKit
    /// and SwiftUI's focus system ask that on their own, all the time.)
    func textViewDidBeginEditing(_ textView: UITextView) {
        if let ink {
            if Date().timeIntervalSince(ink.started) < 0.6 {
                // Focus coming back by itself as the page opened (a menu closing): not a tap.
                DispatchQueue.main.async { textView.resignFirstResponder(); ink.canvas.becomeFirstResponder() }
                return
            }
            finishInk()
        }
        updateRemoveButtons()
    }
    func textViewDidEndEditing(_ textView: UITextView) { updateRemoveButtons() }

    // MARK: Date

    /// The note's date and time: its `created`, which decides the day it's listed under.
    var date: Date { front?.created ?? model.created ?? started }

    /// Moves the note to another date and time. A note still called by its automatic name
    /// ("7th December 2026, 10:53") is renamed to match, and links to it follow.
    func changeDate(to newDate: Date) {
        let date = Date(timeIntervalSince1970: floor(newDate.timeIntervalSince1970))
        guard date != self.date else { return }
        let followName = Vault.isDefaultName(model.name)
        if front == nil { front = Frontmatter(created: date) } else { front?.created = date }
        model.created = date
        if model.url != nil {
            dirty = true
            saveNow()
        }
        if followName {
            var name = Vault.defaultEntryName(date)
            if name.lowercased() != model.name.lowercased(), vault.isNameTaken(name) { name = vault.uniqueName(name) }
            if name != model.name { rename(to: name) }
        }
        store.indexDidChange()
    }

    // MARK: Lists

    private static let listItem = try! NSRegularExpression(pattern: #"^(\s*)([-*+] \[[ xX]\] |[-*+] |(\d+)\. )"#)

    private func continueList(at location: Int) -> Bool {
        let ns = storage.string as NSString
        let line = ns.lineRange(for: NSRange(location: location, length: 0))
        let before = ns.substring(with: NSRange(location: line.location, length: location - line.location))
        guard let m = Self.listItem.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) else { return false }
        let marker = (before as NSString).substring(with: m.range)
        if marker.count == before.count {
            // Empty item: end the list.
            replace(NSRange(location: line.location, length: location - line.location), with: NSAttributedString(string: "", attributes: styler.baseAttributes))
            return true
        }
        var next = marker.replacingOccurrences(of: "[x] ", with: "[ ] ").replacingOccurrences(of: "[X] ", with: "[ ] ")
        if m.range(at: 3).location != NSNotFound, let n = Int((before as NSString).substring(with: m.range(at: 3))) {
            next = (before as NSString).substring(with: m.range(at: 1)) + "\(n + 1). "
        }
        // Typed, so it's one undo step with the rest of the typing.
        textView.insertText("\n" + next)
        return true
    }

    // MARK: Taps on links, tags and attachments

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// Links, #tags, songs and files open on tap, unless the caret is on their line (then you're
    /// editing them, and the tap only moves the caret).
    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, let i = textView.characterIndex(at: g.location(in: textView)), i < storage.length else { return }
        if let a = storage.attribute(.attachment, at: i, effectiveRange: nil) as? NSTextAttachment {
            if let song = a as? SongAttachment { song.open(); return }
            if let place = a as? PlaceAttachment { UIApplication.shared.open(place.place.link); return }
            if let image = a as? ImageAttachment {
                // After the tap is done with, so the text view's own handling of it comes first.
                if image.isPage { DispatchQueue.main.async { self.startInk(on: image) } } else { preview(image.url) }
                return
            }
            if let file = a as? FileAttachment, file.exists { preview(file.url); return }
            return
        }
        let ns = storage.string as NSString
        let caret = textView.selectedRange
        let caretLine = ns.paragraphRange(for: NSRange(location: min(caret.location, ns.length), length: 0))
        let wasEditingHere = textView.isFirstResponder && NSLocationInRange(i, caretLine) && Settings.liveMarkdown
        if let target = storage.attribute(.unspoolLink, at: i, effectiveRange: nil) as? String, !wasEditingHere {
            textView.resignFirstResponder()
            if let meta = vault.entry(named: target) { model.open(.entry(meta.url)) } else { model.open(.named(target)) }
        } else if let key = storage.attribute(.unspoolTag, at: i, effectiveRange: nil) as? String, !wasEditingHere {
            textView.resignFirstResponder()
            model.open(.tag(key))
        } else if let address = storage.attribute(.unspoolURL, at: i, effectiveRange: nil) as? String, !wasEditingHere,
                  let url = UnspoolTextView.webURL(address) {
            textView.resignFirstResponder()
            UIApplication.shared.open(url)
        }
    }

    private func preview(_ url: URL) {
        textView.resignFirstResponder()
        quickLookURL = url
        let ql = QLPreviewController()
        ql.dataSource = self
        present(ql, animated: true)
    }

    // MARK: Footer

    private func layoutFooter() {
        guard textView != nil else { return }
        let pad = container.lineFragmentPadding
        let width = textView.bounds.width - textView.textContainerInset.left - textView.textContainerInset.right - pad * 2
        guard width > 0 else { return }
        let height = footer.isEmpty ? 0 : footer.height(for: width)
        let y = textView.contentSize.height - textView.textContainerInset.bottom + 24
        footer.frame = CGRect(x: textView.textContainerInset.left + pad, y: y, width: width, height: height)
        let bottom = height > 0 ? height + 40 : 0
        if textView.contentInset.bottom != bottom { textView.contentInset.bottom = bottom }
    }

    func refreshFooter() {
        guard store.vault != nil else { return }
        let meta = model.url.flatMap { vault.entry(at: $0) }
        let name = model.name
        var sections: [FooterView.Section] = []
        let sources = vault.backlinks(to: name).filter { $0.url != model.url }
            .sorted { $0.updated > $1.updated }
        if !sources.isEmpty {
            sections.append(.init(title: model.kind == .person ? "Mentioned in" : "Linked from",
                                  rows: sources.prefix(20).map { .init(name: $0.name, detail: FooterView.snippet(in: $0.url, mentioning: name), url: $0.url) }))
        }
        if let meta {
            let related = vault.related(to: meta)
            if !related.isEmpty {
                sections.append(.init(title: "Related", rows: related.map { .init(name: $0.meta.name, detail: $0.reasons.joined(separator: " · "), url: $0.meta.url) }))
            }
        }
        footer.update(sections)
        layoutFooter()
    }
}

extension EditorController: QLPreviewControllerDataSource {
    nonisolated func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
    nonisolated func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        MainActor.assumeIsolated { (quickLookURL ?? URL(fileURLWithPath: "/")) as NSURL }
    }
}

import AppKit
import UnspoolCore

/// NSTextView with side margins, independent top/bottom padding,
/// a placeholder, and hooks the editor controller fills in.
final class EditorTextView: NSTextView {
    /// Tells accessibility clients (typing assistants like Cotabby that draw their own
    /// suggestion overlay) that the text area is the column between the margins, not the
    /// whole window, so their wrapped suggestions line up with Unspool's text.
    override func accessibilityFrame() -> NSRect {
        let f = super.accessibilityFrame()
        let x = textContainerOrigin.x
        guard x > 0, f.width > 2 * x else { return f }
        return f.insetBy(dx: x, dy: 0)
    }

    /// Space on each side of the text. The text fills the rest of the window.
    var sideMargin: CGFloat = 80 { didSet { updateInsets() } }
    /// Width of the text itself.
    var columnWidth: CGFloat { max(0, bounds.width - 2 * textContainerInset.width) }
    var topPadding: CGFloat = 60 { didSet { updateInsets() } }
    var bottomPadding: CGFloat = 160 { didSet { updateInsets() } }

    var placeholder = "" { didSet { if string.isEmpty { needsDisplay = true }; updateNudge() } }
    var placeholderFont = NSFont.systemFont(ofSize: 18) { didSet { if string.isEmpty { needsDisplay = true }; updateNudge() } }
    /// Smaller lines under the placeholder, for someone new ("Type @ to mention someone…").
    var placeholderHint = "" { didSet { if string.isEmpty { needsDisplay = true }; updateNudge() } }

    /// ⌘J (Jump to Selection). Return true when handled (typewriter mode centers exactly).
    var onCenterSelection: (() -> Bool)?
    /// ⌘-click on a #tag: called with its key.
    var onOpenTag: ((String) -> Void)?
    /// ⌘-click on a [[link]]: called with the link target.
    var onOpenLink: ((String) -> Void)?
    /// Files or image data pasted/dropped. Return true when handled.
    var onImportPasteboard: ((NSPasteboard, Int) -> Bool)?
    /// A web address pasted alone on an empty line. Return true when handled (it becomes a card).
    var onPasteLoneLink: ((URL) -> Bool)?
    /// Serializes a range (attachments → `![[name]]`) for copy/drag.
    var markdownForRange: ((NSRange) -> String)?

    // MARK: Geometry

    /// A scrolled document view always sits at its clip view's origin (scrolling moves the
    /// clip's bounds). When AppKit first sizes the text view to fit, the clip view isn't flipped
    /// yet, so it "keeps the top edge" by moving the view down (366 pt in a default window),
    /// and every resize after that kept the gap: short entries started mid-window.
    /// In typewriter mode the editor owns scrolling (it keeps the caret line in the middle).
    /// NSTextView's own "keep the caret visible" scroll would jump the other way on every
    /// keystroke and fight that animation, which is what made typing feel jittery.
    var typewriterOwnsScroll = false

    override func scrollRangeToVisible(_ range: NSRange) {
        if !typewriterOwnsScroll { super.scrollRangeToVisible(range) }
    }

    override func centerSelectionInVisibleArea(_ sender: Any?) {
        if onCenterSelection?() != true { super.centerSelectionInVisibleArea(sender) }
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(superview is NSClipView ? .zero : newOrigin)
    }

    override func setFrameSize(_ newSize: NSSize) {
        #if UNSPOOL_HARNESS
        if newSize != frame.size { FileHandle.standardError.write("DIAG setFrameSize \(frame.size) -> \(newSize)\n".data(using: .utf8)!) }
        #endif
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { updateInsets() }
    }

    private func updateInsets() {
        let h = sideMargin
        // textContainerInset is symmetric; the origin override below moves the
        // column up so the top gets `topPadding` and the bottom gets the rest.
        let size = NSSize(width: h, height: (topPadding + bottomPadding) / 2)
        if textContainerInset != size { textContainerInset = size }
        invalidateTextContainerOrigin()
        needsDisplay = true
        updateNudge()
    }

    override var textContainerOrigin: NSPoint {
        NSPoint(x: textContainerInset.width, y: topPadding)
    }

    // MARK: Memory

    /// AppKit flips the text's content layer to asynchronous drawing once the text has
    /// enough styled runs. That path starts CoreAnimation's Metal renderer: a ~70 MB spike
    /// and ~15 MB of GPU surfaces that stay. Synchronous drawing is plenty for prose, so
    /// watch each content layer and turn async off whenever AppKit turns it on.
    private var asyncWatchers: [ObjectIdentifier: NSKeyValueObservation] = [:]

    private func keepDrawingSynchronous() {
        guard let sublayers = layer?.sublayers else { return }
        for l in sublayers where asyncWatchers[ObjectIdentifier(l)] == nil {
            l.drawsAsynchronously = false
            asyncWatchers[ObjectIdentifier(l)] = l.observe(\.drawsAsynchronously) { layer, _ in
                if layer.drawsAsynchronously { layer.drawsAsynchronously = false }
            }
        }
    }

    override func viewWillDraw() {
        keepDrawingSynchronous()
        super.viewWillDraw()
    }

    override func layout() {
        super.layout()
        keepDrawingSynchronous()
        // The link sits under the drawn prompt, so it follows the font and margins as they settle.
        if nudgeButton?.isHidden == false { updateNudge() }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        keepDrawingSynchronous()
    }

    // MARK: Placeholder

    // MARK: Math results

    /// A sum's answer shown in grey right after the "=" just typed (Apple Notes' Math Results).
    /// Tab puts it in the text; anything else lets it go.
    var mathAnswer: (at: Int, text: String)? {
        didSet { if oldValue?.at != mathAnswer?.at || oldValue?.text != mathAnswer?.text { needsDisplay = true } }
    }

    private func drawMathAnswer() {
        guard let answer = mathAnswer, answer.at > 0, answer.at <= (string as NSString).length,
              let lm = layoutManager, let tc = textContainer, let storage = textStorage else { return }
        let glyph = lm.glyphIndexForCharacter(at: answer.at - 1)
        let rect = lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc)
        let frag = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let font = storage.attribute(.font, at: answer.at - 1, effectiveRange: nil) as? NSFont ?? NSFont.systemFont(ofSize: 16)
        let baseline = frag.minY + lm.location(forGlyphAt: glyph).y
        let s = NSAttributedString(string: answer.text, attributes: [.font: font, .foregroundColor: Theme.secondary.withAlphaComponent(0.8)])
        s.draw(at: NSPoint(x: textContainerOrigin.x + rect.maxX + 1, y: textContainerOrigin.y + baseline - font.ascender))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawMathAnswer()
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: placeholderFont,
            .foregroundColor: Theme.placeholder,
        ]
        let origin = textContainerOrigin
        (placeholder as NSString).draw(at: NSPoint(x: origin.x, y: origin.y), withAttributes: attrs)
        guard !placeholderHint.isEmpty else { return }
        let small = NSFont.systemFont(ofSize: max(12, (placeholderFont.pointSize * 0.72).rounded()))
        let para = NSMutableParagraphStyle()
        para.lineSpacing = small.pointSize * 0.5
        let hint = NSAttributedString(string: placeholderHint, attributes: [
            .font: small, .foregroundColor: Theme.placeholder.withAlphaComponent(0.75), .paragraphStyle: para,
        ])
        let top = origin.y + placeholderFont.boundingRectForFont.height + placeholderFont.pointSize * 1.1
        hint.draw(with: NSRect(x: origin.x, y: top, width: max(100, textContainer?.size.width ?? 500), height: 400),
                  options: [.usesLineFragmentOrigin])
    }

    // MARK: Nudge

    /// An empty journal page offers "need a nudge?" under its grey prompt.
    var showsNudge = false { didSet { nudged = false; updateNudge() } }
    /// Set once a question has replaced the prompt: the link then reads "another one".
    var nudged = false { didSet { updateNudge() } }
    var onNudge: (() -> Void)?
    private var nudgeButton: NudgeButton?

    func updateNudge() {
        let show = showsNudge && string.isEmpty && !placeholder.isEmpty
        guard show else { nudgeButton?.isHidden = true; return }
        let b = nudgeButton ?? {
            let b = NudgeButton(title: "", target: self, action: #selector(nudgeClicked))
            b.isBordered = false
            addSubview(b)
            nudgeButton = b
            return b
        }()
        let small = NSFont.systemFont(ofSize: max(12, (placeholderFont.pointSize * 0.72).rounded()))
        b.attributedTitle = NSAttributedString(string: nudged ? "another one" : "need a nudge?", attributes: [
            .font: small, .foregroundColor: Theme.placeholder, .underlineStyle: NSUnderlineStyle.single.rawValue,
        ])
        b.sizeToFit()
        let origin = textContainerOrigin
        var top = origin.y + placeholderFont.boundingRectForFont.height + placeholderFont.pointSize * 0.6
        if !placeholderHint.isEmpty { top += hintHeight(small) + placeholderFont.pointSize * 0.8 }
        b.setFrameOrigin(NSPoint(x: origin.x - 1, y: top))
        b.isHidden = false
    }

    private func hintHeight(_ small: NSFont) -> CGFloat {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = small.pointSize * 0.5
        let hint = NSAttributedString(string: placeholderHint, attributes: [.font: small, .paragraphStyle: para])
        return ceil(hint.boundingRect(with: NSSize(width: max(100, textContainer?.size.width ?? 500), height: 400),
                                      options: [.usesLineFragmentOrigin]).height) + placeholderFont.pointSize * 0.5
    }

    @objc private func nudgeClicked() { onNudge?() }

    override func didChangeText() {
        super.didChangeText()
        if string.count <= 1 { needsDisplay = true; updateNudge() }
        hideRemoveButton()
    }

    // MARK: Links

    /// Called after a click places the caret (mouse released).
    var onClickPlacedCaret: (() -> Void)?
    /// Called after the mouse selects text (drag, double- or triple-click).
    var onMouseSelected: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), let link = link(at: event) {
            switch link {
            case .note(let target): onOpenLink?(target)
            case .web(let url): NSWorkspace.shared.open(url)
            case .tag(let key): onOpenTag?(key)
            }
            return
        }
        let clicked = convert(event.locationInWindow, from: nil)
        if let start = headingLine(at: clicked), let rect = chevronRect(lineStart: start),
           rect.insetBy(dx: -6, dy: -6).contains(clicked) || (isFolded(start) && isOnFoldPill(start, clicked)) {
            toggleFold(start)
            return
        }
        if !event.modifierFlags.contains(.command), let edge = resizeEdge(at: convert(event.locationInWindow, from: nil)) {
            dragCardWidth(from: (edge.index, edge.rect), event: event)
            return
        }
        // A second click of a double-click: the line must not have moved under the mouse.
        pendingClickCenter?.cancel()
        pendingClickCenter = nil
        super.mouseDown(with: event)  // tracks until the mouse is released
        if selectedRange().length > 0 {
            onMouseSelected?()
        } else if event.clickCount == 1 {
            // Wait out the double-click time: recentering right away slid the text under the
            // mouse, so the second click selected a different word.
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.selectedRange().length == 0 else { return }
                self.pendingClickCenter = nil
                self.onClickPlacedCaret?()
            }
            pendingClickCenter = work
            DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
        }
    }

    private var pendingClickCenter: DispatchWorkItem?

    /// A thin bar beside block quotes (the "> " itself hides away from the caret).
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return }
        let origin = textContainerOrigin
        let glyphs = lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard chars.length > 0 else { return }
        storage.enumerateAttribute(.unspoolQuote, in: chars) { value, range, _ in
            guard value != nil, storage.attribute(.unspoolFolded, at: range.location, effectiveRange: nil) == nil else { return }
            // Measure from the first visible character: hidden "> " glyphs have no real position.
            var first = range.location
            while first < NSMaxRange(range) - 1, storage.attribute(.unspoolMarkup, at: first, effectiveRange: nil) != nil,
                  !lm.isValidGlyphIndex(lm.glyphIndexForCharacter(at: first)) || lm.propertyForGlyph(at: lm.glyphIndexForCharacter(at: first)) == .null {
                first += 1
            }
            let top = lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: first), effectiveRange: nil)
            let bottom = lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: NSMaxRange(range) - 1), effectiveRange: nil)
            // Used rects stop at the text (MarkupHider trims the line spacing off them).
            let height = bottom.maxY - top.minY
            let bar = NSRect(x: origin.x + 1, y: origin.y + top.minY + 2, width: 3, height: max(6, height - 2))
            Theme.tertiary.withAlphaComponent(0.6).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        }
        drawTagPills(chars, lm, storage, origin)
        drawTableLines(chars, lm, storage, origin)
        drawFoldChevrons(chars, lm, storage, origin)
    }

    // MARK: Folding headings

    /// The "•••" pill after a folded heading (clicking it unfolds too).
    private func isOnFoldPill(_ start: Int, _ point: NSPoint) -> Bool {
        guard let lm = layoutManager else { return false }
        let used = lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: start), effectiveRange: nil)
        let pill = NSRect(x: textContainerOrigin.x + used.maxX + 6, y: textContainerOrigin.y + used.midY - 12, width: 44, height: 24)
        return pill.contains(point)
    }

    /// The heading line under the mouse, which shows its fold chevron.
    private var hoveredHeading: Int? {
        didSet { if oldValue != hoveredHeading { needsDisplay = true } }
    }

    /// 1–6 for a "# " … "###### " line starting at `start`, else nil.
    func headingLevel(at start: Int) -> Int? {
        let ns = string as NSString
        var n = 0
        while start + n < ns.length, ns.character(at: start + n) == 35, n < 7 { n += 1 }
        guard (1...6).contains(n), start + n < ns.length, ns.character(at: start + n) == 32 else { return nil }
        return n
    }

    /// What a heading folds: the lines after it, up to the next heading as big or bigger.
    func foldSection(of start: Int) -> NSRange? {
        guard let level = headingLevel(at: start) else { return nil }
        let ns = string as NSString
        let first = NSMaxRange(ns.lineRange(for: NSRange(location: start, length: 0)))
        var i = first
        while i < ns.length {
            if let l = headingLevel(at: i), l <= level { break }
            i = NSMaxRange(ns.lineRange(for: NSRange(location: i, length: 0)))
        }
        // Keep the line break before the next heading, so it stays on its own line.
        var end = i
        if end < ns.length || (end > first && ns.character(at: end - 1) == 10) { end = max(first, end - 1) }
        return end > first ? NSRange(location: first, length: end - first) : nil
    }

    /// Called after a heading is folded or unfolded by hand (the editor remembers it).
    var onFoldsChanged: (() -> Void)?

    func isFolded(_ start: Int) -> Bool {
        guard let storage = textStorage, start < storage.length else { return false }
        return storage.attribute(.unspoolFoldHead, at: start, effectiveRange: nil) != nil
    }

    func toggleFold(_ start: Int) {
        setFold(start, !isFolded(start))
        onFoldsChanged?()
    }

    /// Folds or unfolds the heading starting at `start`. Folding isn't an edit: no undo, nothing saved.
    func setFold(_ start: Int, _ on: Bool, refresh: Bool = true) {
        guard let storage = textStorage, start < storage.length, headingLevel(at: start) != nil else { return }
        if on { storage.addAttribute(.unspoolFoldHead, value: true, range: NSRange(location: start, length: 1)) }
        else { storage.removeAttribute(.unspoolFoldHead, range: NSRange(location: start, length: 1)) }
        if refresh { refreshFolds() }
    }

    /// The folded headings, as their lines ("## Money"), top to bottom.
    var foldedHeadings: [String] {
        guard let storage = textStorage else { return [] }
        let ns = string as NSString
        var out: [String] = []
        storage.enumerateAttribute(.unspoolFoldHead, in: NSRange(location: 0, length: storage.length)) { v, r, _ in
            guard v != nil, headingLevel(at: r.location) != nil else { return }
            out.append(ns.substring(with: ns.lineRange(for: NSRange(location: r.location, length: 0))).trimmingCharacters(in: .newlines))
        }
        return out
    }

    /// Folds the headings whose lines match `lines` (when a note opens).
    func applyFolds(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        let wanted = Set(lines)
        let ns = string as NSString
        var i = 0
        while i < ns.length {
            let line = ns.lineRange(for: NSRange(location: i, length: 0))
            if headingLevel(at: i) != nil, wanted.contains(ns.substring(with: line).trimmingCharacters(in: .newlines)) { setFold(i, true, refresh: false) }
            i = NSMaxRange(line)
        }
        refreshFolds()
    }

    /// Hides exactly what the folded headings cover (a fold inside a fold stays folded inside it), and
    /// forgets folds whose heading is gone. Only re-lays out when something changed.
    func refreshFolds() {
        guard let storage = textStorage, let lm = layoutManager else { return }
        let all = NSRange(location: 0, length: storage.length)
        var gone: [NSRange] = []
        var hidden = IndexSet()
        storage.enumerateAttribute(.unspoolFoldHead, in: all) { v, r, _ in
            guard v != nil else { return }
            let lineStart = (string as NSString).lineRange(for: NSRange(location: r.location, length: 0)).location
            if lineStart != r.location || headingLevel(at: r.location) == nil { gone.append(r); return }
            if let section = foldSection(of: r.location) { hidden.insert(integersIn: section.location..<NSMaxRange(section)) }
        }
        for r in gone { storage.removeAttribute(.unspoolFoldHead, range: r) }
        var now = IndexSet()
        storage.enumerateAttribute(.unspoolFolded, in: all) { v, r, _ in
            if v != nil { now.insert(integersIn: r.location..<NSMaxRange(r)) }
        }
        guard now != hidden else { return }
        let changed = now.symmetricDifference(hidden)
        storage.beginEditing()
        storage.removeAttribute(.unspoolFolded, range: all)
        for r in hidden.rangeView { storage.addAttribute(.unspoolFolded, value: true, range: NSRange(location: r.lowerBound, length: r.count)) }
        storage.endEditing()
        if let first = changed.first, let last = changed.last {
            let span = (string as NSString).paragraphRange(for: NSRange(location: first, length: last - first + 1))
            lm.invalidateGlyphs(forCharacterRange: span, changeInLength: 0, actualCharacterRange: nil)
            lm.invalidateLayout(forCharacterRange: span, actualCharacterRange: nil)
        }
        // The caret mustn't sit inside hidden text.
        let caret = selectedRange().location
        if hidden.contains(caret), caret > 0 {
            var line = caret
            while line > 0, hidden.contains(line) { line -= 1 }
            setSelectedRange(NSRange(location: line, length: 0))
        }
        needsDisplay = true
    }

    /// Folded text whose heading is gone (deleted or changed) comes back.
    func unfoldOrphans() { refreshFolds() }

    /// The chevron's square beside a heading line.
    private func chevronRect(lineStart: Int) -> NSRect? {
        guard let lm = layoutManager, lineStart < (string as NSString).length else { return nil }
        let glyph = lm.glyphIndexForCharacter(at: lineStart)
        let frag = lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        let size: CGFloat = 16
        return NSRect(x: textContainerOrigin.x - size - 10, y: textContainerOrigin.y + frag.midY - size / 2, width: size, height: size)
    }

    private func headingLine(at point: NSPoint) -> Int? {
        guard let lm = layoutManager, let tc = textContainer, (string as NSString).length > 0 else { return nil }
        let p = NSPoint(x: max(point.x, textContainerOrigin.x + 2) - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = lm.glyphIndex(for: p, in: tc)
        let frag = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        guard p.y >= frag.minY - 2, p.y <= frag.maxY + 2 else { return nil }
        let char = lm.characterIndexForGlyph(at: glyph)
        let start = (string as NSString).lineRange(for: NSRange(location: char, length: 0)).location
        return headingLevel(at: start) != nil && foldSection(of: start) != nil ? start : nil
    }

    private func drawFoldChevrons(_ chars: NSRange, _ lm: NSLayoutManager, _ storage: NSTextStorage, _ origin: NSPoint) {
        let ns = string as NSString
        var starts: Set<Int> = []
        if let h = hoveredHeading { starts.insert(h) }
        storage.enumerateAttribute(.unspoolFoldHead, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            // Folded headings show their ▸, unless they're themselves inside a fold.
            if value != nil, storage.attribute(.unspoolFolded, at: range.location, effectiveRange: nil) == nil { starts.insert(range.location) }
        }
        _ = ns
        for start in starts where start < ns.length {
            guard headingLevel(at: start) != nil, let rect = chevronRect(lineStart: start) else { continue }
            let folded = isFolded(start)
            let image = NSImage(systemSymbolName: folded ? "chevron.right" : "chevron.down", accessibilityDescription: folded ? "Unfold" : "Fold")?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [Theme.secondary])))
            image?.draw(in: rect.insetBy(dx: 2, dy: 2), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            if folded, let used = Optional(lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: start), effectiveRange: nil)) {
                // "…" after a folded heading: there's more here.
                let dots = NSAttributedString(string: "•••", attributes: [.font: NSFont.systemFont(ofSize: 9, weight: .bold), .foregroundColor: Theme.tertiary])
                let s = dots.size()
                let pill = NSRect(x: origin.x + used.maxX + 10, y: origin.y + used.midY - 9, width: s.width + 14, height: 18)
                Theme.codeBackground.setFill()
                NSBezierPath(roundedRect: pill, xRadius: 9, yRadius: 9).fill()
                dots.draw(at: NSPoint(x: pill.minX + 7, y: pill.midY - s.height / 2))
            }
        }
    }

    /// Tables, like Apple Notes': a rounded border, a line between every row and column, and the
    /// header row lightly filled. The lines go where the (invisible) pipes are.
    private func drawTableLines(_ chars: NSRange, _ lm: NSLayoutManager, _ storage: NSTextStorage, _ origin: NSPoint) {
        var touched = false
        storage.enumerateAttribute(.unspoolTable, in: chars, options: .longestEffectiveRangeNotRequired) { v, _, stop in
            if v != nil { touched = true; stop.pointee = true }
        }
        guard touched else { return }
        let ns = string as NSString
        let span = MarkdownStyler.widenToTables(ns, chars)
        let border = Theme.secondary.withAlphaComponent(0.35)
        for block in MarkdownStyler.tables(in: ns, range: span) where storage.attribute(.unspoolFolded, at: block[0].location, effectiveRange: nil) == nil {
            func frag(_ line: NSRange) -> NSRect {
                lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: line.location), effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
            }
            // Column edges: the header's pipes.
            var xs: [CGFloat] = []
            let header = block[0]
            for i in header.location..<NSMaxRange(header) where ns.character(at: i) == 124 {
                let g = lm.glyphRange(forCharacterRange: NSRange(location: i, length: 1), actualCharacterRange: nil)
                let r = lm.boundingRect(forGlyphRange: g, in: textContainer!)
                xs.append((origin.x + r.midX).rounded() + 0.5)
            }
            guard xs.count >= 2 else { continue }
            let top = frag(block[0]).minY, bottom = frag(block[block.count - 1]).maxY
            let rule = frag(block[1]).midY.rounded() + 0.5
            let outer = NSRect(x: xs[0], y: top, width: xs[xs.count - 1] - xs[0], height: bottom - top)
            let shape = NSBezierPath(roundedRect: outer, xRadius: 6, yRadius: 6)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            Theme.codeBackground.setFill()
            NSRect(x: outer.minX, y: top, width: outer.width, height: rule - top).fill()
            border.setStroke()
            let grid = NSBezierPath()
            grid.lineWidth = 1
            for x in xs.dropFirst().dropLast() { grid.move(to: NSPoint(x: x, y: top)); grid.line(to: NSPoint(x: x, y: bottom)) }
            grid.move(to: NSPoint(x: outer.minX, y: rule)); grid.line(to: NSPoint(x: outer.maxX, y: rule))
            for line in block.dropFirst(2).dropLast() {
                let y = frag(line).maxY.rounded() + 0.5
                grid.move(to: NSPoint(x: outer.minX, y: y)); grid.line(to: NSPoint(x: outer.maxX, y: y))
            }
            grid.stroke()
            NSGraphicsContext.restoreGraphicsState()
            shape.lineWidth = 1
            border.setStroke()
            shape.stroke()
        }
    }

    /// A soft rounded pill behind each #tag, sized to the tag's font (split across wrapped lines).
    private func drawTagPills(_ chars: NSRange, _ lm: NSLayoutManager, _ storage: NSTextStorage, _ origin: NSPoint) {
        guard let tc = textContainer else { return }
        Theme.tagFill.setFill()
        storage.enumerateAttribute(.unspoolTag, in: chars) { value, range, _ in
            guard value != nil else { return }
            let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont ?? NSFont.systemFont(ofSize: 16)
            let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            lm.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                       in: tc) { rect, _ in
                let g = lm.glyphIndex(for: NSPoint(x: rect.midX, y: rect.midY), in: tc)
                let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
                let raise = storage.attribute(.baselineOffset, at: range.location, effectiveRange: nil) as? CGFloat ?? 0
                let baseline = frag.minY + lm.location(forGlyphAt: g).y - raise
                // A capsule around the letters' middle, roomy on the sides.
                let mid = baseline - font.capHeight / 2
                let height = (font.pointSize * 1.5).rounded()
                let pad = (font.pointSize * 0.5).rounded()
                let pill = NSRect(x: origin.x + rect.minX - pad, y: origin.y + mid - height / 2, width: rect.width + pad * 2, height: height)
                let radius = pill.height / 2
                NSBezierPath(roundedRect: pill, xRadius: radius, yRadius: radius).fill()
            }
        }
    }

    enum Link { case note(String), web(URL), tag(String) }

    /// The [[note]] or web link under the mouse, if any.
    func link(at event: NSEvent) -> Link? {
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        guard let storage = textStorage, storage.length > 0 else { return nil }
        for i in [index, index - 1] where i >= 0 && i < storage.length {
            if let target = storage.attribute(.unspoolLink, at: i, effectiveRange: nil) as? String { return .note(target) }
            if let key = storage.attribute(.unspoolTag, at: i, effectiveRange: nil) as? String { return .tag(key) }
            if let address = storage.attribute(.unspoolURL, at: i, effectiveRange: nil) as? String, let url = Self.webURL(address) {
                return .web(url)
            }
        }
        return nil
    }

    /// "www.x.com" opens as https://www.x.com.
    static func webURL(_ address: String) -> URL? {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = a.range(of: "^[a-z][a-z0-9+.-]*:", options: [.regularExpression, .caseInsensitive]) != nil ? a : "https://" + a
        guard let url = URL(string: full), let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url
    }

    private var linkHoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let linkHoverArea { removeTrackingArea(linkHoverArea) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(a)
        linkHoverArea = a
    }

    /// The text scrolls up under the toolbar; there (the window buttons, the title, the
    /// toolbar buttons) the mouse keeps the arrow, not the I-beam.
    private func isUnderToolbar(_ event: NSEvent) -> Bool {
        guard let window else { return false }
        return !window.contentLayoutRect.contains(event.locationInWindow)
    }

    override func resetCursorRects() {
        guard let window else { return super.resetCursorRects() }
        let below = visibleRect.intersection(convert(window.contentLayoutRect, from: nil))
        if !below.isEmpty { addCursorRect(below, cursor: .iBeam) }
    }

    override func cursorUpdate(with event: NSEvent) {
        if isUnderToolbar(event) { NSCursor.arrow.set(); return }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        if isUnderToolbar(event) { hideRemoveButton(); NSCursor.arrow.set(); return }
        // NSTextView sets the I-beam on every move inside its frame, even where another
        // view (the format bar, the backlinks list, the ✕ on a card) sits on top. Those get the arrow.
        if let content = window?.contentView, let frame = content.superview,
           let hit = content.hitTest(frame.convert(event.locationInWindow, from: nil)), hit !== self {
            if hit !== removeButton && hit !== layoutButton { hideRemoveButton() }
            NSCursor.arrow.set()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        hoveredHeading = headingLine(at: point)
        updateRemoveButton(at: point)
        if resizeEdge(at: point) != nil { NSCursor.resizeLeftRight.set(); return }
        super.mouseMoved(with: event)
        updateLinkCursor(event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hideRemoveButton()
    }

    /// NSTextView sets the I-beam whenever the mouse "enters" it, also when the text grows under a
    /// mouse resting on a toolbar button (the sidebar sliding shut). Under the toolbar it isn't
    /// told, so the cursor stays the arrow.
    override func mouseEntered(with event: NSEvent) {
        if isUnderToolbar(event) { return }
        super.mouseEntered(with: event)
    }

    /// Whether the mouse is on the text itself, not a view on top of it (the format bar, the footer).
    private func isMouseOverText(_ event: NSEvent) -> Bool {
        guard let content = window?.contentView, let frame = content.superview,
              let hit = content.hitTest(frame.convert(event.locationInWindow, from: nil)) else { return true }
        return hit === self
    }

    // MARK: ✕ on cards

    /// Where the card for an attachment is drawn, or nil if it isn't one (set by the editor).
    var cardRect: ((Int) -> NSRect?)?
    var onRemoveCard: ((Int) -> Void)?
    /// A new Settings.cardLayout was picked from the card's layout button.
    var onCardLayoutChanged: (() -> Void)?
    private var hoveredCard: Int?

    /// Beside the ✕: how cards sit in notes (inline, centered, full width), for every card.
    private lazy var layoutButton: NSButton = {
        let b = NSButton(image: NSImage(), target: self, action: #selector(showCardLayoutMenu(_:)))
        b.isBordered = false
        b.imagePosition = .imageOnly
        b.toolTip = "Card layout"
        b.isHidden = true
        addSubview(b)
        return b
    }()

    private static func layoutSymbol(_ layout: String) -> String {
        switch layout {
        case "inline": "text.alignleft"
        case "full": "arrow.left.and.right"
        default: "text.aligncenter"
        }
    }

    private func refreshLayoutButtonImage() {
        layoutButton.image = NSImage(systemSymbolName: Self.layoutSymbol(Settings.cardLayout), accessibilityDescription: "Card layout")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .bold)
                .applying(.init(paletteColors: [NSColor.white.withAlphaComponent(0.92)])))
        layoutButton.wantsLayer = true
        layoutButton.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.38).cgColor
        layoutButton.layer?.cornerRadius = 10
    }

    @objc private func showCardLayoutMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for (title, value) in [("Inline", "inline"), ("Centered", "centered"), ("Full Width", "full")] {
            let item = NSMenuItem(title: title, action: #selector(pickCardLayout(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = Settings.cardLayout == value ? .on : .off
            item.image = NSImage(systemSymbolName: Self.layoutSymbol(value), accessibilityDescription: nil)
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    @objc private func pickCardLayout(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, value != Settings.cardLayout else { return }
        Settings.cardLayout = value
        hideRemoveButton()
        onCardLayoutChanged?()
    }

    /// Journal's small ✕, at the top-right of the card under the mouse.
    private lazy var removeButton: NSButton = {
        let image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Remove")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
                .applying(.init(paletteColors: [NSColor.white.withAlphaComponent(0.92), NSColor.black.withAlphaComponent(0.38)])))
        let b = NSButton(image: image ?? NSImage(), target: self, action: #selector(removeHovered(_:)))
        b.isBordered = false
        b.imagePosition = .imageOnly
        b.toolTip = "Remove from the note"
        b.isHidden = true
        addSubview(b)
        return b
    }()

    /// The card under `point` and where it's drawn.
    private func card(at point: NSPoint) -> (index: Int, rect: NSRect)? {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let char = lm.characterIndexForGlyph(at: lm.glyphIndex(for: p, in: tc))
        guard char < storage.length, isCard(at: char), let rect = cardRect?(char), rect.insetBy(dx: -8, dy: -2).contains(point) else { return nil }
        return (char, rect)
    }

    /// Near the right edge of a card or picture, where dragging resizes it (not in Full Width).
    private func resizeEdge(at point: NSPoint) -> (index: Int, rect: NSRect)? {
        guard Settings.cardLayout != "full", let hit = card(at: point), hit.rect.height >= 44 else { return nil }
        let a = textStorage?.attribute(.attachment, at: hit.index, effectiveRange: nil) as? NSTextAttachment
        guard a?.attachmentCell is CardCell || a?.attachmentCell is ImageAttachmentCell
            || a?.attachmentCell is VideoAttachmentCell || a?.attachmentCell is GalleryCell else { return nil }
        return abs(point.x - hit.rect.maxX) <= 6 ? hit : nil
    }

    /// Drags a card's right edge: every card (inline and centered) gets that width, down to a minimum.
    /// A picture's edge resizes just that picture, saved in the note as `![[name|width]]`.
    private func dragCardWidth(from hit: (index: Int, rect: NSRect), event: NSEvent) {
        let rect = hit.rect
        hideRemoveButton()
        if let picture = textStorage?.attribute(.attachment, at: hit.index, effectiveRange: nil) as? UnspoolAttachment {
            dragPictureWidth(picture, index: hit.index, rect: rect)
            return
        }
        let centered = Settings.cardLayout == "centered"
        let column = (textContainer?.size.width ?? 2000) - (textContainer?.lineFragmentPadding ?? 0) * 2 - 4
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let x = convert(next.locationInWindow, from: nil).x
            let wanted = centered ? (x - rect.midX) * 2 : x - rect.minX
            let width = min(max(Settings.minCardWidth, wanted.rounded()), max(Settings.minCardWidth, column))
            if width != Settings.cardWidth {
                Settings.cardWidth = width
                onCardLayoutChanged?()
            }
            NSCursor.resizeLeftRight.set()
            if next.type == .leftMouseUp { break }
        }
    }

    private func dragPictureWidth(_ picture: UnspoolAttachment, index: Int, rect: NSRect) {
        let centered = Settings.cardLayout == "centered"
        let column = (textContainer?.size.width ?? 2000) - (textContainer?.lineFragmentPadding ?? 0) * 2 - 2
        var changed = false
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let x = convert(next.locationInWindow, from: nil).x
            let wanted = centered ? (x - rect.midX) * 2 : x - rect.minX
            let width = min(max(120, wanted.rounded()), column)
            if width != picture.width {
                picture.width = width
                changed = true
                layoutManager?.invalidateLayout(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
                needsDisplay = true
            }
            NSCursor.resizeLeftRight.set()
            if next.type == .leftMouseUp { break }
        }
        // The width lives in the note's text (`|width`), so it's an edit to save.
        if changed, shouldChangeText(in: NSRange(location: index, length: 1), replacementString: nil) { didChangeText() }
    }

    func updateRemoveButton(at point: NSPoint) {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return hideRemoveButton() }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let char = lm.characterIndexForGlyph(at: lm.glyphIndex(for: p, in: tc))
        guard char < storage.length, storage.attribute(.attachment, at: char, effectiveRange: nil) != nil,
              let card = cardRect?(char), card.insetBy(dx: -2, dy: -2).contains(point) else { return hideRemoveButton() }
        hoveredCard = char
        let d: CGFloat = 22
        let slim = card.height < 44
        removeButton.frame = NSRect(x: card.maxX - (slim ? 4 : 8) - d, y: slim ? card.midY - d / 2 : card.minY + 8, width: d, height: d)
        removeButton.isHidden = false
        refreshLayoutButtonImage()
        let l: CGFloat = 20
        layoutButton.frame = NSRect(x: removeButton.frame.minX - 6 - l, y: removeButton.frame.midY - l / 2, width: l, height: l)
        layoutButton.isHidden = false
    }

    func hideRemoveButton() {
        hoveredCard = nil
        if removeButton.isHidden == false { removeButton.isHidden = true }
        if layoutButton.isHidden == false { layoutButton.isHidden = true }
    }

    #if UNSPOOL_HARNESS
    func removeHoveredForTesting() { removeHovered(nil) }
    #endif

    @objc private func removeHovered(_ sender: Any?) {
        guard let index = hoveredCard else { return }
        hideRemoveButton()
        onRemoveCard?(index)
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        updateLinkCursor(event)
    }

    /// ⌘ over a [[link]] shows the pointing hand (⌘-click follows it), like Xcode and Obsidian.
    private func updateLinkCursor(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard visibleRect.contains(point), !isUnderToolbar(event), isMouseOverText(event) else { return }
        if event.modifierFlags.contains(.command), link(at: event) != nil {
            NSCursor.pointingHand.set()
        } else if event.type == .flagsChanged {
            NSCursor.iBeam.set()
        }
    }

    // MARK: Pasteboard (attachments, markdown copy)

    /// Continuity Camera (Take Photo, Scan Documents, Add Sketch from an iPhone or iPad): the text view
    /// says it takes pictures and PDFs, and what comes back goes in like a paste.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        if let returnType, Self.cameraTypes.contains(returnType), onImportPasteboard != nil { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    private static let cameraTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, .pdf, .init("public.jpeg"), .init("public.heic")]

    override func readSelection(from pboard: NSPasteboard) -> Bool {
        if let handler = onImportPasteboard, pboard.availableType(from: Self.cameraTypes) != nil, handler(pboard, selectedRange().location) { return true }
        return super.readSelection(from: pboard)
    }

    override func paste(_ sender: Any?) {
        if pasteLinkOverSelection(from: .general) { return }
        if let handler = onPasteLoneLink, selectedRange().length == 0,
           let text = NSPasteboard.general.string(forType: .string), let url = WebCard.loneURL(text), handler(url) { return }
        if let handler = onImportPasteboard, handler(NSPasteboard.general, selectedRange().location) { return }
        pasteAsPlainText(sender)
    }

    /// Select some words and paste a web address: they become [words](address).
    func pasteLinkOverSelection(from pb: NSPasteboard) -> Bool {
        let sel = selectedRange()
        guard sel.length > 0, sel.length < 500,
              let address = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !address.contains(where: \.isWhitespace), address.contains("://") || address.lowercased().hasPrefix("www."),
              Self.webURL(address) != nil else { return false }
        let words = (string as NSString).substring(with: sel)
        guard !words.contains("\n"), !words.contains("\u{FFFC}") else { return false }
        let label = words.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        let link = NSAttributedString(string: "[\(label)](\(address))", attributes: typingAttributes)
        replace(sel, with: link)
        return true
    }

    /// A plain-text view only enables Paste when the clipboard holds text. Screenshots and
    /// images copied from other apps hold only image data, so ⌘V silently did nothing.
    static let attachmentTypes: [NSPasteboard.PasteboardType] = [
        .fileURL, .png, .tiff, NSPasteboard.PasteboardType("public.jpeg"), NSPasteboard.PasteboardType("public.heic"),
    ]

    private func canPasteAttachment(_ action: Selector?) -> Bool {
        action == #selector(paste(_:)) && isEditable && NSPasteboard.general.availableType(from: Self.attachmentTypes) != nil
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        canPasteAttachment(item.action) || super.validateMenuItem(item)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        canPasteAttachment(item.action) || super.validateUserInterfaceItem(item)
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let markdown = markdownForRange else { return super.writeSelection(to: pboard, types: types) }
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        guard !ranges.isEmpty else { return false }
        let text = ranges.map(markdown).joined(separator: "\n")
        pboard.declareTypes([.string], owner: nil)
        return pboard.setString(text, forType: .string)
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + [.fileURL, .png, .tiff]
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        let isFiles = pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        let isImage = pb.availableType(from: [.png, .tiff]) != nil && pb.string(forType: .string) == nil
        if (isFiles || isImage) && sender.draggingSource as? NSTextView !== self, let handler = onImportPasteboard {
            let point = convert(sender.draggingLocation, from: nil)
            let index = characterIndexForInsertion(at: point)
            if handler(pb, index) { return true }
        }
        return super.performDragOperation(sender)
    }

    // MARK: Programmatic edits that undo correctly

    /// Called once a typed key's insertion has completely finished (space, letters, Return, Tab).
    /// Editing during the key's own change notification makes TextKit resize the page from
    /// half-done layout and back, which flashes the scrollbar; here the key's edit is closed.
    var onDidInsertText: (() -> Void)?

    /// Just before typed text goes in (the suggestion lists use it).
    var onWillInsertText: ((String) -> Void)?

    override func insertText(_ string: Any, replacementRange: NSRange) {
        if replacementRange.location == NSNotFound, NSApp.currentEvent?.type == .keyDown,
           let typed = (string as? String) ?? (string as? NSAttributedString)?.string {
            onWillInsertText?(typed)
        }
        super.insertText(keepingCardsOnTheirOwnLine(string, replacementRange), replacementRange: replacementRange)
        onDidInsertText?()
    }

    /// On a line with a card the line is as tall as the card, and so was the caret. Keep it text-sized,
    /// standing on the text's baseline.
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        var r = rect
        if let font = typingAttributes[.font] as? NSFont, let lm = layoutManager, lm.numberOfGlyphs > 0 {
            let natural = ceil(font.ascender - font.descender) + 2
            let length = (string as NSString).length
            let char = min(selectedRange().location, length - 1)
            let glyph = lm.glyphIndexForCharacter(at: max(0, char))
            let frag = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            // Judged by the line, not the rect macOS offers: right after a card at the end of the
            // note it offers a short caret at the card's bottom, which is just as wrong.
            if frag.height > natural * 1.8, frag.offsetBy(dx: 0, dy: textContainerOrigin.y).insetBy(dx: -4, dy: -4).contains(NSPoint(x: frag.minX + 1, y: rect.midY)) {
                let baseline = frag.minY + textContainerOrigin.y + lm.location(forGlyphAt: glyph).y
                r.origin.y = baseline - ceil(font.ascender) - 1
                r.size.height = natural
            }
        }
        super.drawInsertionPoint(in: r, color: color, turnedOn: flag)
    }

    private func isCard(at index: Int) -> Bool {
        guard let storage = textStorage, index >= 0, index < storage.length else { return false }
        // Cards, pictures and files: anything drawn in place of a character.
        return storage.attribute(.attachment, at: index, effectiveRange: nil) is NSTextAttachment
    }

    /// A card is one character, so the caret can sit just after (or before) it on its line, and
    /// typing there put text beside the card. Text typed there goes on the next (or previous) line.
    private func keepingCardsOnTheirOwnLine(_ string: Any, _ replacementRange: NSRange) -> Any {
        // Inline cards sit in the line like a word, so text may go beside them.
        guard !hasMarkedText(), Settings.cardLayout != "inline" else { return string }
        let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        guard !text.isEmpty, !text.hasPrefix("\n") else { return string }
        let at = replacementRange.location != NSNotFound ? replacementRange : selectedRange()
        guard at.length == 0 else { return string }
        let ns = self.string as NSString
        if isCard(at: at.location - 1) { return "\n" + text }
        if isCard(at: at.location), at.location == 0 || ns.character(at: at.location - 1) == 10 { return text + "\n" }
        return string
    }

    override func insertNewline(_ sender: Any?) {
        super.insertNewline(sender)
        onDidInsertText?()
    }

    /// Tab / ⇧Tab in a table: next or previous cell (the editor answers; false outside tables).
    var onTableTab: ((Bool) -> Bool)?

    override func insertBacktab(_ sender: Any?) {
        if onTableTab?(false) == true { return }
        super.insertBacktab(sender)
    }

    override func insertTab(_ sender: Any?) {
        if mathAnswer == nil, onTableTab?(true) == true { return }
        if let answer = mathAnswer, selectedRange() == NSRange(location: answer.at, length: 0) {
            mathAnswer = nil
            insertText(answer.text, replacementRange: selectedRange())
            return
        }
        super.insertTab(sender)
        onDidInsertText?()
    }

    /// Swaps a word the way an input method does, through the same path as a typed key.
    /// TextKit would size the page right away from the not-yet-measured paragraph (a few points
    /// off), then fix it: a scrollbar twitch. With resizing held for the swap, it sizes the page
    /// once, on its next layout pass.
    func replaceWhileTyping(_ range: NSRange, with string: String) {
        let before = paragraphHeight(at: range)
        isVerticallyResizable = false
        insertText(string, replacementRange: range)
        isVerticallyResizable = true
        // A fix that adds or removes a line: grow or shrink the page by exactly that, once.
        let change = paragraphHeight(at: NSRange(location: range.location, length: (string as NSString).length)) - before
        guard abs(change) > 0.5 else { return }
        if frame.height <= minSize.height + 0.5 {
            // Held at the window's height: a note under a screen long, so measuring it all is exact and cheap.
            sizeToFit()
        } else {
            setFrameSize(NSSize(width: frame.width, height: max(minSize.height, frame.height + change)))
        }
    }

    /// The laid-out height of the paragraph holding `range`.
    private func paragraphHeight(at range: NSRange) -> CGFloat {
        guard let lm = layoutManager, let tc = textContainer else { return 0 }
        let paragraph = (string as NSString).paragraphRange(for: range)
        let glyphs = lm.glyphRange(forCharacterRange: paragraph, actualCharacterRange: nil)
        return lm.boundingRect(forGlyphRange: glyphs, in: tc).height
    }

    func replace(_ range: NSRange, with string: NSAttributedString, selectAfter: Bool = true) {
        guard let storage = textStorage, shouldChangeText(in: range, replacementString: string.string) else { return }
        storage.replaceCharacters(in: range, with: string)
        didChangeText()
        if selectAfter { setSelectedRange(NSRange(location: range.location + string.length, length: 0)) }
    }
}

extension NSAttributedString.Key {
    /// Target name of a [[wiki link]], set by the markdown styler.
    static let unspoolLink = NSAttributedString.Key("UnspoolLink")
}

/// The "need a nudge?" link: a pointing hand over it, even inside the text view.
final class NudgeButton: NSButton {
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}


import AppKit
import UnspoolCore

struct PickerItem {
    enum Payload {
        case entry(URL)
        case createPerson(String)
        /// A [[link]] to a note that doesn't exist yet: makes it.
        case createNote(String)
        case text(String)
    }

    var title: String
    var subtitle: String = ""
    var symbol: String?
    var payload: Payload
    /// Words to emphasize in the subtitle (search matches).
    var highlight: [String] = []
}

/// Tiny fuzzy matcher: exact > prefix > word-prefix > substring > subsequence.
enum Fuzzy {
    static func score(_ query: String, _ candidate: String) -> Int? {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return 0 }
        let c = candidate.lowercased()
        if c == q { return 10_000 }
        if c.hasPrefix(q) { return 8_000 - c.count }
        if let r = c.range(of: q) {
            let atWord = r.lowerBound == c.startIndex || !c[c.index(before: r.lowerBound)].isLetter
            return (atWord ? 6_000 : 4_000) - c.distance(from: c.startIndex, to: r.lowerBound)
        }
        var qi = q.startIndex
        var gaps = 0
        for ch in c {
            if qi == q.endIndex { break }
            if ch == q[qi] { qi = q.index(after: qi) } else { gaps += 1 }
        }
        return qi == q.endIndex ? max(1, 2_000 - gaps) : nil
    }

    /// Best matches for `query` by name; ties go to the most recently edited.
    static func rank(_ entries: [EntryMeta], query: String, limit: Int) -> [EntryMeta] {
        var scored: [(meta: EntryMeta, score: Int)] = []
        for m in entries {
            if let s = score(query, m.name) { scored.append((m, s)) }
        }
        scored.sort { a, b in a.score != b.score ? a.score > b.score : a.meta.updated > b.meta.updated }
        return scored.prefix(limit).map(\.meta)
    }
}

/// One small floating list used for [[ / @ autocomplete (anchored at the caret,
/// the editor keeps focus) and for quick open / quick dump (centered, with a field).
final class PickerPanel: NSPanel, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private(set) var items: [PickerItem] = []
    var onChoose: ((PickerItem) -> Void)?
    var onQuery: ((String) -> Void)?
    var onCancel: (() -> Void)?

    let field: NSTextField?
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let hint = NSTextField(labelWithString: "")
    private let keyable: Bool
    private let rowHeight: CGFloat = 38
    private let width: CGFloat

    var selectedIndex: Int? { table.selectedRow >= 0 ? table.selectedRow : nil }
    var query: String { field?.stringValue ?? "" }

    init(placeholder: String?, width: CGFloat = 320) {
        keyable = placeholder != nil
        self.width = width
        if let placeholder {
            let f = NSTextField()
            f.placeholderString = placeholder
            f.isBordered = false
            f.drawsBackground = false
            f.focusRingType = .none
            f.font = NSFont.systemFont(ofSize: 18)
            f.cell?.usesSingleLineMode = true
            f.cell?.lineBreakMode = .byTruncatingTail
            field = f
        } else {
            field = nil
        }
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 100),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        hasShadow = true
        backgroundColor = .clear
        isOpaque = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = true

        let fx = NSVisualEffectView()
        fx.material = .popover
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 10
        fx.layer?.masksToBounds = true
        contentView = fx

        let column = NSTableColumn(identifier: .init("c"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = rowHeight
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        table.refusesFirstResponder = true
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        fx.addSubview(scroll)

        hint.font = NSFont.systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        fx.addSubview(hint)

        if let field {
            field.delegate = self
            fx.addSubview(field)
        }
    }

    override var canBecomeKey: Bool { keyable }
    override var canBecomeMain: Bool { false }

    func setItems(_ newItems: [PickerItem], preselect: Bool, emptyHint: String = "") {
        items = newItems
        table.reloadData()
        if preselect, !items.isEmpty {
            table.selectRowIndexes([0], byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
        hint.stringValue = items.isEmpty ? emptyHint : ""
        relayout()
    }

    private func relayout() {
        let visibleRows = CGFloat(min(items.count, 8))
        let fieldH: CGFloat = field == nil ? 0 : 48
        let hintH: CGFloat = items.isEmpty && !hint.stringValue.isEmpty ? 30 : 0
        let listH = visibleRows * rowHeight + (items.isEmpty ? 0 : 8)
        let height = max(fieldH + listH + hintH, field == nil ? 0 : 48)
        var frame = self.frame
        // Keep the top edge fixed; anchored panels are repositioned by show(at:) anyway.
        frame.origin.y += frame.height - height
        frame.size = NSSize(width: width, height: height)
        setFrame(frame, display: true)
        field?.frame = NSRect(x: 16, y: height - 40, width: width - 32, height: 26)
        scroll.frame = NSRect(x: 0, y: hintH + 4, width: width, height: listH - (items.isEmpty ? 0 : 8))
        hint.frame = NSRect(x: 16, y: 8, width: width - 32, height: 16)
        if let row = selectedIndex { table.scrollRowToVisible(row) }
    }

    /// Shows just below (or above, if there's no room) a caret rect in screen coordinates.
    func show(at caretRect: NSRect, parent: NSWindow) {
        let height = frame.height
        let screen = parent.screen?.visibleFrame ?? NSScreen.main!.visibleFrame
        var origin = NSPoint(x: caretRect.minX - 12, y: caretRect.minY - 6 - height)
        if origin.y < screen.minY { origin.y = caretRect.maxY + 6 }
        origin.x = min(max(screen.minX + 4, origin.x), screen.maxX - width - 4)
        setFrameOrigin(origin)
        if parent.childWindows?.contains(self) != true { parent.addChildWindow(self, ordered: .above) }
        orderFront(nil)
    }

    func showCentered(over parent: NSWindow) {
        let pf = parent.frame
        setFrame(NSRect(x: pf.midX - width / 2, y: pf.maxY - pf.height * 0.28 - 48, width: width, height: 48), display: false)
        relayout()
        parent.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil)
        if let field { makeFirstResponder(field) }
        outside.start(for: self) { [weak self] in self?.onCancel?() }
    }

    private var dismissing = false
    private let outside = OutsideClick()

    func dismiss() {
        dismissing = true
        outside.stop()
        AppModel.trimMemorySoon()
        parent?.removeChildWindow(self)
        orderOut(nil)
        dismissing = false
    }

    /// Quick open / quick dump close when you click anywhere else, like a popover.
    override func resignKey() {
        super.resignKey()
        if keyable, isVisible, !dismissing { onCancel?() }
    }

    func moveSelection(_ delta: Int) {
        guard !items.isEmpty else { return }
        let current = selectedIndex ?? (delta > 0 ? -1 : items.count)
        let next = min(items.count - 1, max(0, current + delta))
        table.selectRowIndexes([next], byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    @discardableResult
    func chooseSelected() -> Bool {
        guard let i = selectedIndex, i < items.count else { return false }
        onChoose?(items[i])
        return true
    }

    /// The suggestion list never becomes the key window (the editor keeps typing focus), so
    /// AppKit would spend every click on trying to activate it. Choose the row directly.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            let point = table.convert(event.locationInWindow, from: nil)
            let row = table.row(at: point)
            if row >= 0, row < items.count, table.visibleRect.contains(point) {
                table.selectRowIndexes([row], byExtendingSelection: false)
                onChoose?(items[row])
                return
            }
        }
        super.sendEvent(event)
    }

    @objc private func clicked(_ sender: Any?) {
        let row = table.clickedRow
        guard row >= 0, row < items.count else { return }
        onChoose?(items[row])
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }

    // MARK: Field

    func controlTextDidChange(_ obj: Notification) { onQuery?(query) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveUp(_:)): moveSelection(-1); return true
        case #selector(NSResponder.moveDown(_:)): moveSelection(1); return true
        case #selector(NSResponder.insertNewline(_:)):
            if !chooseSelected(), let first = items.first, selectedIndex == nil, items.count == 1 { onChoose?(first) }
            return true
        case #selector(NSResponder.cancelOperation(_:)): onCancel?(); return true
        default: return false
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("PickerRow")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? PickerRowView ?? PickerRowView()
        cell.identifier = id
        cell.configure(items[row])
        return cell
    }
}

private final class PickerRowView: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var titleTop: NSLayoutConstraint!
    private var titleCentered: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        title.font = NSFont.systemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        subtitle.font = NSFont.systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.maximumNumberOfLines = 1
        subtitle.usesSingleLineMode = true
        icon.contentTintColor = .secondaryLabelColor
        for v in [title, subtitle, icon] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 0),
        ])
        titleTop = title.topAnchor.constraint(equalTo: topAnchor, constant: 3)
        titleCentered = title.centerYAnchor.constraint(equalTo: centerYAnchor)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The subtitle with each search word in the primary color, semibold.
    private static func emphasize(_ text: String, _ words: [String]) -> NSAttributedString {
        // One line, cut with … (an attributed value drops the label's own truncation).
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let s = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para,
        ])
        let ns = text as NSString
        for word in words where !word.isEmpty {
            var from = 0
            while from < ns.length {
                let r = ns.range(of: word, options: [.caseInsensitive, .diacriticInsensitive],
                                 range: NSRange(location: from, length: ns.length - from))
                guard r.location != NSNotFound else { break }
                s.addAttributes([.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.labelColor], range: r)
                from = NSMaxRange(r)
            }
        }
        return s
    }

    func configure(_ item: PickerItem) {
        title.stringValue = item.title
        subtitle.attributedStringValue = Self.emphasize(item.subtitle, item.highlight)
        // No subtitle: center the title instead of leaving an empty line under it.
        subtitle.isHidden = item.subtitle.isEmpty
        titleTop.isActive = !item.subtitle.isEmpty
        titleCentered.isActive = item.subtitle.isEmpty
        icon.image = item.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    }
}

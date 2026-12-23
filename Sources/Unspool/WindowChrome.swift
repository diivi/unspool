import AppKit
import UnspoolCore

/// The window's glass toolbar, like the iPhone's: the note's name with a menu and
/// "Fri, 4 Dec · 10 words · 2-day streak" under it over the text; the + menu, New Entry and the
/// sidebar button over the sidebar. Size, font, timer and light/dark stay in the bottom bar.
@MainActor
final class WindowToolbar: NSObject, NSToolbarDelegate {
    static let title = NSToolbarItem.Identifier("title")
    static let divider = NSToolbarItem.Identifier("divider")
    static let add = NSToolbarItem.Identifier("add")
    static let new = NSToolbarItem.Identifier("new")
    static let sidebar = NSToolbarItem.Identifier("sidebar")

    let toolbar = NSToolbar(identifier: "UnspoolMain")
    let titleView = TitleView()
    private weak var splitView: NSSplitView?
    /// Builds the + menu each time it opens, so checkmarks and titles are current.
    var addMenu: () -> NSMenu = { NSMenu() }

    init(splitView: NSSplitView) {
        self.splitView = splitView
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.showsBaselineSeparator = false
    }

    func setTitle(_ title: String, subtitle: String) {
        titleView.set(title: title, subtitle: subtitle)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.title, .flexibleSpace, Self.divider, .flexibleSpace, Self.add, Self.new, Self.sidebar]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case Self.title:
            let item = NSToolbarItem(itemIdentifier: id)
            item.view = titleView
            item.isBordered = false
            item.label = "Title"
            item.visibilityPriority = .high
            return item
        case Self.divider:
            guard let splitView else { return nil }
            return NSTrackingSeparatorToolbarItem(identifier: id, splitView: splitView, dividerIndex: 0)
        case Self.add:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Add")
            item.label = "Add"
            item.toolTip = "Add to this note"
            item.showsIndicator = false
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            return item
        case Self.new:
            return button(id, symbol: "square.and.pencil", label: "New Entry", tip: "New entry (⌘N)",
                          action: #selector(MainWindowController.newEntry(_:)))
        case Self.sidebar:
            return button(id, symbol: "sidebar.right", label: "History", tip: "Show or hide history (⌘\\)",
                          action: #selector(MainWindowController.toggleHistory(_:)))
        default:
            return nil
        }
    }

    private func button(_ id: NSToolbarItem.Identifier, symbol: String, label: String, tip: String, action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.label = label
        item.toolTip = tip
        item.action = action
        item.isBordered = true
        return item
    }
}

extension WindowToolbar: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for item in addMenu().items {
            item.menu?.removeItem(item)
            menu.addItem(item)
        }
        CameraMenuItem.fill(menu)
    }

    func menuDidClose(_ menu: NSMenu) {
        // Wait for the chosen item's action to run before the camera item goes back to the File menu.
        DispatchQueue.main.async { CameraMenuItem.giveBack() }
    }
}

/// "Tiles ⌄" over "Fri, 4 Dec, 2:46 PM · 10 words · 2-day streak". A click on the name opens the
/// note's menu; a click on the date line changes the date.
final class TitleView: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let chevron = NSImageView()
    private let subtitleLabel = NSTextField(labelWithString: "")
    var makeMenu: () -> NSMenu? = { nil }
    /// A click on the date line. nil: it opens the menu like the name.
    var onDate: ((NSView) -> Void)?

    init() {
        super.init(frame: .zero)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        chevron.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Note menu")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        chevron.contentTintColor = .secondaryLabelColor
        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail

        let top = NSStackView(views: [titleLabel, chevron])
        top.spacing = 4
        let stack = NSStackView(views: [top, subtitleLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for label in [titleLabel, subtitleLabel] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            heightAnchor.constraint(equalToConstant: 32),
        ])
        titleLabel.toolTip = "Rename, show in Finder, move to Trash"
        subtitleLabel.toolTip = "Change the date"
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(title: String, subtitle: String) {
        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
        subtitleLabel.isHidden = subtitle.isEmpty
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        let w = max(titleLabel.intrinsicContentSize.width + 17, subtitleLabel.isHidden ? 0 : subtitleLabel.intrinsicContentSize.width)
        return NSSize(width: min(420, max(120, ceil(w) + 8)), height: 32)
    }

    override func mouseDown(with event: NSEvent) {
        let point = subtitleLabel.convert(event.locationInWindow, from: nil)
        if let onDate, !subtitleLabel.isHidden, subtitleLabel.bounds.insetBy(dx: -6, dy: -2).contains(point) {
            onDate(subtitleLabel)
            return
        }
        guard let menu = makeMenu() else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.midX - 60, y: -4), in: self)
    }

    override var isFlipped: Bool { true }
}

/// A short message in a glass capsule at the bottom of the text, gone after two seconds.
final class Toast: NSView {
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?

    init() {
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false

        let background: NSView
        let holder = NSView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(label)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 17
            glass.contentView = holder
            background = glass
        } else {
            let blur = NSVisualEffectView()
            blur.material = .popover
            blur.blendingMode = .withinWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = 17
            blur.layer?.masksToBounds = true
            blur.addSubview(holder)
            NSLayoutConstraint.activate([
                holder.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
                holder.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
                holder.topAnchor.constraint(equalTo: blur.topAnchor),
                holder.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
            ])
            background = blur
        }
        background.translatesAutoresizingMaskIntoConstraints = false
        addSubview(background)
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            background.topAnchor.constraint(equalTo: topAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),
            label.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -16),
            label.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            heightAnchor.constraint(equalToConstant: 34),
            widthAnchor.constraint(lessThanOrEqualToConstant: 520),
        ])
        alphaValue = 0
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    var message: String { label.stringValue }

    func show(_ message: String) {
        hideWork?.cancel()
        label.stringValue = message
        isHidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            animator().alphaValue = 1
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.4
                self.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                guard let self, self.alphaValue == 0 else { return }
                self.isHidden = true
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    // Clicks pass through to the text.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The top of the text fades into the background under the toolbar, so the note's name stays
/// readable over whatever has scrolled up behind it.
final class TopFade: NSView {
    /// How much of the height is solid before the fade starts.
    var solid: CGFloat = 0 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let h = bounds.height
        guard h > 0 else { return }
        let c = Theme.background
        let gradient = NSGradient(colorsAndLocations: (c, 0), (c.withAlphaComponent(0.9), min(0.9, solid / h)),
                                  (c.withAlphaComponent(0), 1))
        // -90°: from the top (solid) down to the bottom (clear).
        gradient?.draw(in: bounds, angle: -90)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A calendar and a time field in a popover, for moving a note to another date. The change is
/// made when the popover closes (Done, Return or a click elsewhere); Escape leaves it as it was.
final class DatePopover: NSViewController, NSPopoverDelegate {
    private let calendar = NSDatePicker()
    private let time = NSDatePicker()
    private let onChange: (Date) -> Void
    private let original: Date
    private var cancelled = false
    let popover = NSPopover()

    init(date: Date, onChange: @escaping (Date) -> Void) {
        self.onChange = onChange
        original = date
        super.init(nibName: nil, bundle: nil)
        popover.contentViewController = self
        popover.behavior = .transient
        popover.delegate = self
        for picker in [calendar, time] { picker.dateValue = date }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        calendar.datePickerStyle = .clockAndCalendar
        calendar.datePickerElements = .yearMonthDay
        calendar.isBezeled = false
        calendar.drawsBackground = false
        calendar.target = self
        calendar.action = #selector(dayPicked(_:))
        time.datePickerStyle = .textFieldAndStepper
        time.datePickerElements = .hourMinute
        let done = NSButton(title: "Done", target: self, action: #selector(done(_:)))
        done.keyEquivalent = "\r"
        done.bezelStyle = .push
        let row = NSStackView(views: [NSTextField(labelWithString: "Time"), time, NSView(), done])
        row.spacing = 8
        let stack = NSStackView(views: [calendar, row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
        view = stack
    }

    func show(below view: NSView) {
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
        view.window?.makeFirstResponder(nil)
    }

    @objc private func dayPicked(_ sender: Any?) {}

    @objc private func done(_ sender: Any?) { popover.performClose(sender) }

    override func cancelOperation(_ sender: Any?) {
        cancelled = true
        popover.performClose(sender)
    }

    func popoverDidClose(_ notification: Notification) {
        guard !cancelled else { return }
        let cal = Calendar.current
        let day = cal.dateComponents([.year, .month, .day], from: calendar.dateValue)
        let hm = cal.dateComponents([.hour, .minute], from: time.dateValue)
        var parts = day
        parts.hour = hm.hour
        parts.minute = hm.minute
        // Keeps the seconds when only the day changed, so the time reads the same.
        parts.second = cal.component(.second, from: original)
        if let date = cal.date(from: parts), date != original { onChange(date) }
    }
}

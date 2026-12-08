import AppKit
import UnspoolCore
import UserNotifications

/// Unspool → Settings… (⌘,): General, Writing, Appearance and Notifications, the Mac way (a tab per
/// pane in the toolbar). Every change applies at once; there's nothing to save.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private weak var main: MainWindowController?
    private let tabs = NSTabViewController()
    private var panes: [SettingsPane] = []

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .preference
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(main: MainWindowController, pane: Int? = nil) {
        self.main = main
        if panes.isEmpty { build() }
        if let pane { tabs.selectedTabViewItemIndex = pane }
        panes.filter(\.isViewLoaded).forEach { $0.refresh() }
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    private func build() {
        guard let main else { return }
        panes = [GeneralPane(main: main), WritingPane(main: main), AppearancePane(main: main), NotificationsPane(main: main)]
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = []
        for pane in panes {
            let item = NSTabViewItem(viewController: pane)
            item.label = pane.title ?? ""
            item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
            tabs.addTabViewItem(item)
        }
        window?.contentViewController = tabs
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // The menus and the bar under the page change some of these too.
        panes.filter(\.isViewLoaded).forEach { $0.refresh() }
    }
}

/// One pane: rows of label + control, laid out in a grid, sized to fit.
@MainActor
class SettingsPane: NSViewController {
    let main: MainWindowController
    var symbol: String { "gear" }
    let grid = NSGridView()

    init(main: MainWindowController, title: String) {
        self.main = main
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        grid.rowSpacing = 12
        grid.columnSpacing = 10
        grid.translatesAutoresizingMaskIntoConstraints = false
        let box = NSView()
        box.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: box.topAnchor, constant: 24),
            grid.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -24),
            grid.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 32),
            grid.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -32),
            box.widthAnchor.constraint(equalToConstant: 520),
        ])
        view = box
        addRows()
        if grid.numberOfColumns > 0 {
            grid.column(at: 0).xPlacement = .trailing
        }
        refresh()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
        // Each pane sizes the window to itself.
        view.layoutSubtreeIfNeeded()
        preferredContentSize = view.fittingSize
    }

    func addRows() {}
    func refresh() {}

    // MARK: Helpers

    @discardableResult
    func row(_ label: String, _ views: NSView...) -> NSGridRow {
        let l = NSTextField(labelWithString: label.isEmpty ? "" : label + ":")
        let r = grid.addRow(with: [l, views.count == 1 ? views[0] : stack(views)])
        r.rowAlignment = .firstBaseline
        return r
    }

    /// A gray line under the row above, explaining it.
    func note(_ text: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        l.textColor = .secondaryLabelColor
        l.preferredMaxLayoutWidth = 330
        grid.addRow(with: [NSGridCell.emptyContentView, l]).topPadding = -6
        return l
    }

    func space() {
        grid.addRow(with: [NSGridCell.emptyContentView]).height = 4
    }

    func stack(_ views: [NSView]) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.spacing = 8
        s.alignment = .firstBaseline
        return s
    }

    func checkbox(_ title: String, _ action: Selector) -> NSButton {
        NSButton(checkboxWithTitle: title, target: self, action: action)
    }

    func popup(_ items: [String], _ action: Selector) -> NSPopUpButton {
        let p = NSPopUpButton(frame: .zero, pullsDown: false)
        p.addItems(withTitles: items)
        p.target = self
        p.action = action
        return p
    }

    func button(_ title: String, _ action: Selector) -> NSButton {
        NSButton(title: title, target: self, action: action)
    }

    func timePicker(_ action: Selector) -> NSDatePicker {
        let p = NSDatePicker()
        p.datePickerStyle = .textFieldAndStepper
        p.datePickerElements = .hourMinute
        p.target = self
        p.action = action
        return p
    }

    static func date(minutes: Int) -> Date {
        Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
    }

    static func minutes(_ date: Date) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
}

// MARK: General

private final class GeneralPane: SettingsPane {
    override var symbol: String { "gearshape" }
    private let folder = NSPathControl()
    private var lock: NSButton!
    private var lockAfter: NSPopUpButton!
    private let lockAfterValues = [0, 1, 5, 15, 60]

    init(main: MainWindowController) { super.init(main: main, title: "General") }
    required init?(coder: NSCoder) { fatalError() }

    override func addRows() {
        folder.pathStyle = .popUp
        folder.isEditable = false
        folder.target = self
        folder.action = #selector(changeFolder)
        row("Notes folder", folder, button("Change…", #selector(changeFolder)))
        _ = note("Every note is a plain Markdown file in this folder. Put it in iCloud Drive to have it on your iPhone too.")
        space()
        lock = checkbox("Lock with Touch ID", #selector(toggleLock))
        row("Privacy", lock)
        lockAfter = popup(["Right away", "After 1 minute", "After 5 minutes", "After 15 minutes", "After 1 hour"], #selector(pickLockAfter))
        row("", lockAfter)
        _ = note("Locks when \(Settings.appName) has been in the background this long. Lock it yourself any time with ⌃⌘L.")
    }

    override func refresh() {
        folder.url = main.model.vault.root
        lock.state = Settings.lockEnabled ? .on : .off
        lockAfter.isEnabled = Settings.lockEnabled
        lockAfter.selectItem(at: lockAfterValues.firstIndex(of: Settings.lockAfterMinutes) ?? 2)
    }

    @objc private func changeFolder() {
        main.showWindow(nil)
        main.changeFolder(nil)
    }

    @objc private func toggleLock() { main.toggleLockEnabled(nil); refresh() }

    @objc private func pickLockAfter() {
        Settings.lockAfterMinutes = lockAfterValues[max(0, lockAfter.indexOfSelectedItem)]
    }
}

// MARK: Writing

private final class WritingPane: SettingsPane {
    override var symbol: String { "textformat" }
    private var font: NSPopUpButton!
    private var size: NSPopUpButton!
    private var typewriter: NSButton!
    private var live: NSButton!
    private var hide: NSButton!
    private var autocorrect: NSButton!
    private var quiet: NSButton!
    private var streaks: NSButton!
    private let faces = [("Sans", "sans"), ("Serif", "serif"), ("Mono", "mono"), ("Rounded", "rounded")]

    init(main: MainWindowController) { super.init(main: main, title: "Writing") }
    required init?(coder: NSCoder) { fatalError() }

    override func addRows() {
        font = popup([], #selector(pickFont))
        row("Font", font)
        size = popup(Settings.fontSizes.map { "\(Int($0))px" }, #selector(pickSize))
        row("Size", size)
        _ = note("Every other font installed on this Mac is in the font button under the page. Size: also ⌘+ and ⌘−. Both are for every note; to make one line bigger, use a heading (⌘1, ⌘2, ⌘3).")
        space()
        autocorrect = checkbox("Fix typos as you type", #selector(toggleAutocorrect))
        row("Typing", autocorrect)
        typewriter = checkbox("Typewriter scrolling (keep the line you're on in the middle)", #selector(toggleTypewriter))
        row("", typewriter)
        space()
        live = checkbox("Show formatting as you type", #selector(toggleLive))
        row("Markdown", live)
        hide = checkbox("Hide the # ** [[ ]] marks, except on the line you're on", #selector(toggleHide))
        row("", hide)
        space()
        quiet = checkbox("Quiet page: just the writing", #selector(toggleQuiet))
        row("Focus", quiet)
        streaks = checkbox("Show my writing streak", #selector(toggleStreaks))
        row("", streaks)
        _ = note("A quiet page has no word count or streak up top and no linked or similar notes under a journal note, and the bar under the page fades while you type (move the mouse to bring it back). Goals keep their own streaks either way.")
    }

    override func refresh() {
        font.removeAllItems()
        for (name, value) in faces {
            font.addItem(withTitle: name)
            font.lastItem?.representedObject = value
            font.lastItem?.attributedTitle = NSAttributedString(string: name, attributes: [.font: Theme.font(for: value, size: 13)])
        }
        let current = Settings.font
        if !faces.contains(where: { $0.1 == current }) {
            let family = current.split(separator: ":", maxSplits: 1).last.map(String.init) ?? current
            font.addItem(withTitle: family)
            font.lastItem?.representedObject = current
        }
        font.selectItem(at: font.indexOfItem(withRepresentedObject: current))
        size.selectItem(at: Settings.fontSizes.firstIndex(of: Settings.fontSize) ?? 1)
        typewriter.state = Settings.typewriter ? .on : .off
        live.state = Settings.liveMarkdown ? .on : .off
        hide.state = Settings.hideMarkup ? .on : .off
        hide.isEnabled = Settings.liveMarkdown
        autocorrect.state = Settings.autocorrect ? .on : .off
        quiet.state = Settings.quietPage ? .on : .off
        streaks.state = Settings.showStreaks ? .on : .off
    }

    @objc private func pickFont() {
        guard let value = font.selectedItem?.representedObject as? String else { return }
        main.setFont(value)
    }

    @objc private func pickSize() {
        let i = size.indexOfSelectedItem
        guard Settings.fontSizes.indices.contains(i) else { return }
        main.setFontSize(Settings.fontSizes[i])
    }

    @objc private func toggleTypewriter() { main.toggleTypewriter(nil); refresh() }
    @objc private func toggleLive() { main.toggleLiveMarkdown(nil); refresh() }
    @objc private func toggleHide() { main.toggleHideMarkup(nil); refresh() }
    @objc private func toggleAutocorrect() { main.toggleAutocorrect(nil); refresh() }
    @objc private func toggleQuiet() { Settings.quietPage.toggle(); refresh() }
    @objc private func toggleStreaks() { Settings.showStreaks.toggle(); main.sidebar.reload(); refresh() }
}

// MARK: Appearance

private final class AppearancePane: SettingsPane {
    override var symbol: String { "paintpalette" }
    private let theme = NSSegmentedControl(labels: ["Like macOS", "Light", "Dark"], trackingMode: .selectOne, target: nil, action: nil)
    private var swatches: [SwatchButton] = []
    private let accentName = NSTextField(labelWithString: "")
    private let preview = TagPreview()

    init(main: MainWindowController) { super.init(main: main, title: "Appearance") }
    required init?(coder: NSCoder) { fatalError() }

    override func addRows() {
        theme.target = self
        theme.action = #selector(pickTheme)
        row("Theme", theme)
        _ = note("Switch quickly with ⇧⌘L.")
        space()
        swatches = Theme.accents.map { a in
            let b = SwatchButton(id: a.id, name: a.name)
            b.target = self
            b.action = #selector(pickAccent(_:))
            return b
        }
        accentName.textColor = .secondaryLabelColor
        let row = stack(swatches + [accentName])
        row.alignment = .centerY
        row.spacing = 10
        self.row("Tag color", row)
        self.row("", preview)
        _ = note("The color of #tags in your notes.")
    }

    override func refresh() {
        theme.selectedSegment = Settings.theme == "light" ? 1 : Settings.theme == "dark" ? 2 : 0
        for s in swatches { s.isChosen = s.id == Settings.accent }
        accentName.stringValue = Theme.accents.first { $0.id == Settings.accent }?.name ?? ""
        preview.needsDisplay = true
    }

    @objc private func pickTheme() {
        main.setTheme([nil, "light", "dark"][theme.selectedSegment])
    }

    @objc private func pickAccent(_ sender: SwatchButton) {
        main.setAccent(sender.id)
        refresh()
    }
}

/// A line of a note with two #tags, drawn the way the editor draws them, in the chosen color.
private final class TagPreview: NSView {
    private let size: CGFloat = 15

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 330).isActive = true
        heightAnchor.constraint(equalToConstant: 44).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var firstBaselineOffsetFromTop: CGFloat { 27 }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        Theme.background.setFill()
        box.fill()
        Theme.cardBorder.setStroke()
        box.stroke()

        let font = NSFont.systemFont(ofSize: size)
        let small = NSFont.systemFont(ofSize: (size * 0.84).rounded())
        let baseline: CGFloat = 27
        var x: CGFloat = 14
        func text(_ string: String, _ attrs: [NSAttributedString.Key: Any], at y: CGFloat) -> CGFloat {
            let a = NSAttributedString(string: string, attributes: attrs)
            let f = attrs[.font] as! NSFont
            a.draw(at: NSPoint(x: x, y: y - f.ascender))
            return a.size().width
        }
        x += text("Long walk after dinner", [.font: font, .foregroundColor: Theme.text], at: baseline)
        for tag in ["walks", "family"] {
            x += (size * 0.8).rounded()
            let hash = NSAttributedString(string: "#", attributes: [.font: small])
            let word = NSAttributedString(string: tag, attributes: [.font: small])
            let width = hash.size().width + word.size().width
            let pad = (size * 0.5).rounded()
            let height = (size * 1.5).rounded()
            let mid = baseline - font.capHeight / 2
            let pill = NSRect(x: x - pad, y: mid - height / 2, width: width + pad * 2, height: height)
            Theme.tagFill.setFill()
            NSBezierPath(roundedRect: pill, xRadius: height / 2, yRadius: height / 2).fill()
            let y = baseline - ((font.capHeight - small.capHeight) / 2).rounded()
            x += text("#", [.font: small, .foregroundColor: Theme.tag.withAlphaComponent(0.5)], at: y)
            x += text(tag, [.font: small, .foregroundColor: Theme.tag], at: y)
            x += pad
        }
    }
}

/// A round color swatch; the chosen one gets a ring.
private final class SwatchButton: NSButton {
    let id: String
    var isChosen = false { didSet { needsDisplay = true } }

    init(id: String, name: String) {
        self.id = id
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        isBordered = false
        title = ""
        toolTip = name
        setAccessibilityLabel(name)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 22).isActive = true
        heightAnchor.constraint(equalToConstant: 22).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let a = Theme.accents.first { $0.id == id }
        let color = (dark ? a?.dark : a?.light).map(NSColor.init(srgbHex:)) ?? .controlAccentColor
        let dot = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
        color.setFill()
        dot.fill()
        if id == "system" {
            // Like macOS: a split dot, so it reads as "the system's".
            NSColor.white.withAlphaComponent(0.5).setFill()
            let half = NSBezierPath()
            half.move(to: NSPoint(x: bounds.midX, y: bounds.midY))
            half.appendArc(withCenter: NSPoint(x: bounds.midX, y: bounds.midY), radius: bounds.width / 2 - 4, startAngle: 90, endAngle: 270)
            half.close()
            half.fill()
        }
        if isChosen {
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 2
            color.withAlphaComponent(0.6).setStroke()
            ring.stroke()
        }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

// MARK: Notifications

private final class NotificationsPane: SettingsPane {
    override var symbol: String { "bell" }
    private var daily: NSButton!
    private var dailyTime: NSDatePicker!
    private var skip: NSButton!
    private var goals: NSButton!
    private var goalTime: NSDatePicker!
    private let goalList = NSStackView()
    private var goalChecks: [(key: String, box: NSButton)] = []
    private var blocked: NSTextField!
    private var openSystem: NSButton!
    private var blockedRows: [NSGridRow] = []
    private let noNudge = NSTextField(wrappingLabelWithString: "")

    init(main: MainWindowController) { super.init(main: main, title: "Notifications") }
    required init?(coder: NSCoder) { fatalError() }

    override func addRows() {
        daily = checkbox("Remind me to write", #selector(toggleDaily))
        dailyTime = timePicker(#selector(pickDailyTime))
        row("Daily", daily, dailyTime, button("Preview", #selector(previewDaily)))
        skip = checkbox("Not on days I've already written", #selector(toggleSkip))
        row("", skip)
        space()
        goals = checkbox("Nudge me about goals", #selector(toggleGoals))
        goalTime = timePicker(#selector(pickGoalTime))
        row("Goals", goals, goalTime, button("Preview", #selector(previewGoals)))
        _ = note("Only on days a goal needs: a daily goal not done yet, the last days of a week or month when every one is needed, or (on Sundays) behind pace for the year.")
        goalList.orientation = .vertical
        goalList.alignment = .leading
        goalList.spacing = 6
        row("", goalList)
        noNudge.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        noNudge.textColor = .secondaryLabelColor
        noNudge.preferredMaxLayoutWidth = 330
        row("", noNudge)
        blocked = note("")
        blocked.textColor = .systemRed
        openSystem = button("Open Notification Settings…", #selector(openSystemSettings))
        blockedRows = [grid.row(at: grid.numberOfRows - 1), row("", openSystem)]
        blockedRows.forEach { $0.isHidden = true }
    }

    override func refresh() {
        daily.state = Settings.dailyReminder ? .on : .off
        dailyTime.dateValue = Self.date(minutes: Settings.dailyReminderTime)
        skip.state = Settings.dailyReminderSkipIfWritten ? .on : .off
        [dailyTime, skip].forEach { ($0 as NSControl).isEnabled = Settings.dailyReminder }
        goals.state = Settings.goalNudges ? .on : .off
        goalTime.dateValue = Self.date(minutes: Settings.goalNudgeTime)
        goalTime.isEnabled = Settings.goalNudges

        goalList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        goalChecks = []
        let habits = main.model.vault.entries.filter { $0.kind == .habit }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let muted = Settings.mutedGoals
        let entries = main.model.vault.entries
        var quiet: [String] = []
        for meta in habits {
            guard meta.goal.flatMap(HabitGoal.parse) != nil, !Habit.isMeasured(meta, in: entries) else { quiet.append(meta.name); continue }
            let box = checkbox(meta.name + (meta.goal.map { " (\($0))" } ?? ""), #selector(toggleGoal(_:)))
            box.state = muted.contains(meta.key) ? .off : .on
            box.isEnabled = Settings.goalNudges
            goalList.addArrangedSubview(box)
            goalChecks.append((meta.key, box))
        }
        if habits.isEmpty {
            let l = NSTextField(labelWithString: "No goals yet. Add one in the sidebar's Goals tab.")
            l.textColor = .tertiaryLabelColor
            goalList.addArrangedSubview(l)
        }
        noNudge.stringValue = quiet.isEmpty ? "" : "No nudges for \(ListFormatter.localizedString(byJoining: quiet)): they have no count to keep (like “3 a week”)."
        noNudge.isHidden = quiet.isEmpty

        Reminders.status { [weak self] status in
            guard let self else { return }
            let denied = status == .denied && Reminders.anyOn
            self.blocked.stringValue = denied ? "macOS is blocking \(Settings.appName)'s notifications. Allow them in System Settings → Notifications → \(Settings.appName)." : ""
            self.blockedRows.forEach { $0.isHidden = !denied }
            self.view.layoutSubtreeIfNeeded()
            self.preferredContentSize = self.view.fittingSize
        }
    }

    /// Turning a kind on asks macOS for permission the first time.
    private func changed() {
        if Reminders.anyOn { Reminders.requestPermission { [weak self] _ in self?.refresh() } }
        Reminders.reschedule()
        refresh()
    }

    @objc private func toggleDaily() { Settings.dailyReminder = daily.state == .on; changed() }
    @objc private func toggleSkip() { Settings.dailyReminderSkipIfWritten = skip.state == .on; changed() }
    @objc private func toggleGoals() { Settings.goalNudges = goals.state == .on; changed() }
    @objc private func pickDailyTime() { Settings.dailyReminderTime = Self.minutes(dailyTime.dateValue); Reminders.rescheduleSoon() }
    @objc private func pickGoalTime() { Settings.goalNudgeTime = Self.minutes(goalTime.dateValue); Reminders.rescheduleSoon() }

    @objc private func toggleGoal(_ sender: NSButton) {
        guard let key = goalChecks.first(where: { $0.box === sender })?.key else { return }
        var muted = Settings.mutedGoals
        if sender.state == .on { muted.remove(key) } else { muted.insert(key) }
        Settings.mutedGoals = muted
        Reminders.rescheduleSoon()
    }

    @objc private func previewDaily() {
        Reminders.requestPermission { _ in
            Reminders.sendPreview(Reminders.daily(streak: self.main.model.activity.log.streak(), wroteToday: false))
        }
    }

    @objc private func previewGoals() {
        let entries = main.model.vault.entries
        // Today's real one, or an example when no goal needs today.
        let content = Reminders.goals(on: Date(), entries: entries) ?? {
            let c = UNMutableNotificationContent()
            c.title = "Gym"
            c.body = "1 more this week, today's the last day."
            c.sound = .default
            return c
        }()
        Reminders.requestPermission { _ in Reminders.sendPreview(content) }
    }

    @objc private func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

import AppKit
import CoreLocation
import UnspoolCore

/// The first launch: hello, what happens to your notes, where they live, reminders, Memories'
/// permissions, then "just write" or the tour. Help › Welcome to Unspool shows it again.
@MainActor
final class WelcomeWindowController: NSWindowController, NSWindowDelegate {
    enum Finish { case write, tour }

    private static var current: WelcomeWindowController?
    private var onFinish: (Finish, URL) -> Void
    private let stage = NSView()
    private let threads = ThreadsView()
    private let back = PillButton("back", .plain, target: nil, action: nil)
    private let dots = NSStackView()
    private var index = 0
    private var pages: [() -> NSView] = []
    private var pageView: NSView?
    private var timers: [Timer] = []

    // Choices
    private var folder: URL
    private var folderCards: [ChoiceCard] = []
    private var folderInfo: NSTextField?
    private let daily = NSSwitch()
    private let goals = NSSwitch()
    private let dailyTime = NSDatePicker()
    private let goalTime = NSDatePicker()
    private var location: CLLocationManager?
    private var locationWatch: LocationWatch?
    private var permissionRows: [(PillButton, () -> PhotoSource.Access)] = []

    static func show(onFinish: @escaping (Finish, URL) -> Void) {
        if let current { current.window?.makeKeyAndOrderFront(nil); return }
        let c = WelcomeWindowController(onFinish: onFinish)
        current = c
        c.window?.center()
        c.showWindow(nil)
        NSApp.activateUnlessQuiet()
    }

    private init(onFinish: @escaping (Finish, URL) -> Void) {
        self.onFinish = onFinish
        folder = Settings.folder
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 640),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.backgroundColor = Theme.background
        window.isReleasedWhenClosed = false
        window.title = "Welcome to \(Settings.appName)"
        super.init(window: window)
        window.delegate = self
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        guard let content = window?.contentView else { return }
        threads.frame = content.bounds
        threads.autoresizingMask = [.width, .height]
        content.addSubview(threads)
        stage.translatesAutoresizingMaskIntoConstraints = false
        stage.wantsLayer = true
        content.addSubview(stage)

        back.target = self
        back.action = #selector(goBack)
        content.addSubview(back)

        dots.orientation = .horizontal
        dots.spacing = 7
        dots.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(dots)

        NSLayoutConstraint.activate([
            stage.topAnchor.constraint(equalTo: content.topAnchor),
            stage.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stage.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stage.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -44),
            back.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            back.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            dots.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            dots.centerYAnchor.constraint(equalTo: back.centerYAnchor),
        ])

        pages = [hello, privacy, whereNotes, reminders, memories, ready]
        for _ in pages {
            let d = NSView()
            d.wantsLayer = true
            d.layer?.cornerRadius = 3.5
            d.translatesAutoresizingMaskIntoConstraints = false
            d.widthAnchor.constraint(equalToConstant: 7).isActive = true
            d.heightAnchor.constraint(equalToConstant: 7).isActive = true
            dots.addArrangedSubview(d)
        }
        show(0, forward: true, animated: false)
    }

    #if UNSPOOL_HARNESS
    static var shown: WelcomeWindowController? { current }
    func jump(to i: Int) { show(i, forward: true) }
    func threadPoints() -> [CGPoint] { threads.points() }
    func threadInfo() -> String { threads.animationInfo() }
    #endif

    // MARK: Paging

    private func show(_ i: Int, forward: Bool, animated: Bool = true) {
        timers.forEach { $0.invalidate() }
        timers = []
        index = i
        let next = pages[i]()
        next.translatesAutoresizingMaskIntoConstraints = true
        next.frame = stage.bounds
        next.autoresizingMask = [.width, .height]
        next.wantsLayer = true
        let old = pageView
        pageView = next
        stage.addSubview(next)
        back.isHidden = i == 0
        // The thread moves to another corner on every step.
        threads.move(to: i, animated: animated)
        for (n, d) in dots.arrangedSubviews.enumerated() {
            d.layer?.backgroundColor = (n == i ? Theme.text : Theme.tertiary.withAlphaComponent(0.6)).cgColor
        }
        guard animated, let old else { old?.removeFromSuperview(); return }
        let shift: CGFloat = forward ? 70 : -70
        next.alphaValue = 0
        next.frame.origin.x = shift
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.38
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            old.animator().alphaValue = 0
            old.animator().frame.origin.x = -shift
            next.animator().alphaValue = 1
            next.animator().frame.origin.x = 0
        }, completionHandler: { old.removeFromSuperview() })
    }

    @objc private func goNext() {
        guard index + 1 < pages.count else { return }
        show(index + 1, forward: true)
    }

    @objc private func goBack() {
        guard index > 0 else { return }
        show(index - 1, forward: false)
    }

    /// A page: the picture up top, a headline, a line or two, whatever controls, then buttons.
    private func page(visual: NSView, title: String, body: String, extra: [NSView] = [], buttons: [NSView]) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(visual)
        stack.setCustomSpacing(30, after: visual)
        let head = Onboarding.headline(title)
        stack.addArrangedSubview(head)
        stack.setCustomSpacing(10, after: head)
        let text = Onboarding.body(body)
        stack.addArrangedSubview(text)
        for v in extra { stack.addArrangedSubview(v) }
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(26, after: last) }
        let row = NSStackView(views: buttons)
        row.spacing = 10
        stack.addArrangedSubview(row)

        let wrap = NSView()
        wrap.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: wrap.centerXAnchor),
            // Every page ends the same short way above the page dots; a shorter page gets its spare room on top.
            stack.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -30),
            stack.topAnchor.constraint(greaterThanOrEqualTo: wrap.topAnchor, constant: 40),
        ])
        return wrap
    }

    private func next(_ title: String = "continue") -> PillButton {
        PillButton(title, .primary, target: self, action: #selector(goNext))
    }

    /// `v` centered in a box w wide and just as tall as `v` (plus a little room for shadows).
    private func centered(_ v: NSView, _ w: CGFloat) -> NSView {
        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        v.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(v)
        NSLayoutConstraint.activate([v.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                                     v.topAnchor.constraint(equalTo: box.topAnchor, constant: 6),
                                     v.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6),
                                     box.widthAnchor.constraint(equalToConstant: w)])
        return box
    }

    private func sized(_ v: NSView, _ w: CGFloat, _ h: CGFloat) -> NSView {
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: w).isActive = true
        v.heightAnchor.constraint(equalToConstant: h).isActive = true
        return v
    }

    /// A rounded card with a soft shadow, for the pictures.
    private func framed(_ v: NSView, _ w: CGFloat, _ h: CGFloat) -> NSView {
        let holder = NSView()
        holder.wantsLayer = true
        holder.shadow = NSShadow()
        holder.layer?.shadowOpacity = 0.16
        holder.layer?.shadowRadius = 18
        holder.layer?.shadowOffset = NSSize(width: 0, height: -6)
        v.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: holder.leadingAnchor), v.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            v.topAnchor.constraint(equalTo: holder.topAnchor), v.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        ])
        return sized(holder, w, h)
    }

    // MARK: 1. Hello

    private func hello() -> NSView {
        page(visual: logoAbove(framed(ClipView("hello", radius: 14), 560, 280)),
             title: "hey 👋 this is \(Settings.appName).",
             body: "a journal that stays out of your way. you write, it keeps track of the rest: tags, people, goals, the song you had on repeat.",
             buttons: [next("let's go")])
    }

    /// The app's icon over `v`.
    private func logoAbove(_ v: NSView) -> NSView {
        let logo = NSImageView(image: NSApp.applicationIconImage)
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.widthAnchor.constraint(equalToConstant: 72).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 72).isActive = true
        let stack = NSStackView(views: [logo, v])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 18
        return stack
    }

    // MARK: 2. Yours

    private func privacy() -> NSView {
        let tiles: [(String, String)] = [
            ("person.crop.circle.badge.xmark", "no account"),
            ("eye.slash", "no tracking,\nno ads"),
            ("antenna.radiowaves.left.and.right.slash", "nothing\nsent to us"),
            ("doc.text", "plain text\nfiles"),
        ]
        let row = NSStackView()
        row.spacing = 16
        var views: [NSView] = []
        for (symbol, caption) in tiles {
            let t = Tile(symbol: symbol, caption: caption)
            row.addArrangedSubview(sized(t, 128, 116))
            views.append(t)
        }
        let fine = Onboarding.body("\(Settings.appName) only goes online for stuff you ask for: a song's cover, a link's preview, a place's name from Apple Maps. never to us.",
                                   size: 12, color: Theme.tertiary, width: 470)
        let v = page(visual: centered(row, 4 * 128 + 3 * 16),
                     title: "your notes are yours. like, actually.",
                     body: "no sign-up, no analytics, no ads. nothing you write ever reaches us, the people who make \(Settings.appName). every note is a plain text file on your Mac that opens in any app, forever.",
                     extra: [fine], buttons: [next("nice")])
        popIn(views)
        return v
    }

    /// Tiles rise in one after another, then their symbols bounce.
    private func popIn(_ views: [NSView]) {
        for (n, v) in views.enumerated() {
            v.alphaValue = 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25 + 0.12 * Double(n)) {
                v.layer?.add(Self.rise(), forKey: "rise")
                v.alphaValue = 1
                (v as? Tile)?.bounce()
            }
        }
    }

    private static func rise() -> CAAnimation {
        let a = CASpringAnimation(keyPath: "transform.translation.y")
        a.fromValue = -24
        a.toValue = 0
        a.damping = 12
        a.initialVelocity = 2
        a.duration = a.settlingDuration
        return a
    }

    // MARK: 3. Where

    private func whereNotes() -> NSView {
        folderCards = []
        let row = NSStackView()
        row.spacing = 16
        let local = Self.localFolder
        let options: [(String, String, String, URL?)] = [
            ("laptopcomputer", "this Mac", "Documents › \(Settings.appName)", local),
            ("icloud", "iCloud Drive", Self.iCloudFolder.map { Self.isAppContainer($0) ? "syncs with \(Settings.appName) on iPhone" : "on all your Macs" } ?? "", Self.iCloudFolder),
            ("folder", "somewhere else", "pick any folder", nil),
        ]
        for (n, (symbol, title, caption, url)) in options.enumerated() {
            if n == 1, url == nil { continue }
            let card = ChoiceCard(symbol: symbol, title: title, caption: caption)
            card.tag = n
            card.target = self
            card.action = #selector(folderPicked(_:))
            card.represented = url
            row.addArrangedSubview(sized(card, 190, 170))
            folderCards.append(card)
        }
        // The folder already in use, if it isn't one of the two above, shows on the third card.
        if let other = folderCards.last, !folderCards.contains(where: { $0.represented == folder }) {
            other.represented = folder
            other.caption = Self.short(folder)
            other.isPath = true
        }
        let info = Onboarding.body("", size: 13, color: Theme.secondary)
        folderInfo = info
        let v = page(visual: centered(row, CGFloat(folderCards.count) * 190 + CGFloat(folderCards.count - 1) * 16),
                     title: "where should your notes live?",
                     body: "each note is a file in this folder. you can move it later in Settings.",
                     extra: [info], buttons: [PillButton("continue", .primary, target: self, action: #selector(folderChosen))])
        refreshFolder()
        popIn(folderCards)
        return v
    }

    static var localFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(Settings.appName, isDirectory: true)
    }

    /// The iPhone app's iCloud folder when this Mac has it, otherwise a Unspool folder in iCloud Drive.
    static var iCloudFolder: URL? {
        let fm = FileManager.default
        let mobile = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents", isDirectory: true)
        if let id = Bundle.main.bundleIdentifier {
            let container = mobile.appendingPathComponent("iCloud~" + id.replacingOccurrences(of: ".", with: "~") + "/Documents", isDirectory: true)
            if fm.fileExists(atPath: container.path) { return container }
        }
        let drive = mobile.appendingPathComponent("com~apple~CloudDocs", isDirectory: true)
        return fm.fileExists(atPath: drive.path) ? drive.appendingPathComponent(Settings.appName, isDirectory: true) : nil
    }

    static func isAppContainer(_ url: URL) -> Bool { url.path.contains("/iCloud~") }

    private static func short(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
    }

    @objc private func folderPicked(_ sender: ChoiceCard) {
        if sender.tag == 2 {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Use Folder"
            panel.message = "Pick a folder for your notes. Any .md files already in it show up in \(Settings.appName)."
            panel.beginSheetModal(for: window!) { [weak self] r in
                guard let self, r == .OK, let url = panel.url else { return }
                sender.represented = url
                sender.caption = Self.short(url)
                sender.isPath = true
                self.folder = url
                self.refreshFolder()
            }
            return
        }
        if let url = sender.represented { folder = url }
        refreshFolder()
    }

    private func refreshFolder() {
        for c in folderCards { c.isSelected = c.represented?.standardizedFileURL == folder.standardizedFileURL }
        let n = Self.noteCount(in: folder)
        folderInfo?.stringValue = n > 0 ? "\(n) \(n == 1 ? "note" : "notes") already in there. they'll show up." : "empty for now. your first note goes here."
    }

    private static func noteCount(in url: URL) -> Int {
        let fm = FileManager.default
        var n = 0
        for sub in ["", "People", "Goals"] {
            let dir = sub.isEmpty ? url : url.appendingPathComponent(sub)
            n += ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".md") }.count
        }
        return n
    }

    @objc private func folderChosen() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Settings.folder = folder
        goNext()
    }

    // MARK: 4. Reminders

    private func reminders() -> NSView {
        let scene = BannerScene()
        func line(_ sw: NSSwitch, _ text: String, _ picker: NSDatePicker) -> NSView {
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            let row = NSStackView(views: [sw, label(text), spacer, picker])
            row.spacing = 12
            row.translatesAutoresizingMaskIntoConstraints = false
            row.widthAnchor.constraint(equalToConstant: 440).isActive = true
            return row
        }
        let rows = NSStackView(views: [line(daily, "a daily “write today?”", dailyTime),
                                       line(goals, "a nudge when a goal needs today", goalTime)])
        rows.orientation = .vertical
        rows.spacing = 10
        for (sw, picker, minutes) in [(daily, dailyTime, Settings.dailyReminderTime), (goals, goalTime, Settings.goalNudgeTime)] {
            sw.controlSize = .small
            sw.state = .on
            sw.target = self
            sw.action = #selector(switchChanged)
            picker.datePickerElements = .hourMinute
            picker.datePickerStyle = .textFieldAndStepper
            picker.isBordered = false
            picker.dateValue = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
        }
        let v = page(visual: framed(scene, 560, 260),
                     title: "want a little nudge?",
                     body: "a reminder to write, and a heads-up when a goal needs today, like gym day when you haven't gone yet. both optional, both in Settings later.",
                     extra: [rows],
                     buttons: [PillButton("not now", .secondary, target: self, action: #selector(remindersSkipped)),
                               PillButton("sounds good", .primary, target: self, action: #selector(remindersChosen))])
        return v
    }

    private func label(_ s: String) -> NSTextField {
        let f = NSTextField(labelWithString: s)
        f.font = .systemFont(ofSize: 14)
        f.textColor = Theme.text
        return f
    }

    @objc private func switchChanged() {
        dailyTime.isEnabled = daily.state == .on
        goalTime.isEnabled = goals.state == .on
    }

    @objc private func remindersSkipped() {
        Settings.dailyReminder = false
        Settings.goalNudges = false
        goNext()
    }

    @objc private func remindersChosen() {
        func minutes(_ d: Date) -> Int { let c = Calendar.current.dateComponents([.hour, .minute], from: d); return (c.hour ?? 0) * 60 + (c.minute ?? 0) }
        Settings.dailyReminderTime = minutes(dailyTime.dateValue)
        Settings.goalNudgeTime = minutes(goalTime.dateValue)
        let wantsDaily = daily.state == .on, wantsGoals = goals.state == .on
        guard wantsDaily || wantsGoals else { remindersSkipped(); return }
        Reminders.requestPermission { [weak self] granted in
            Settings.dailyReminder = granted && wantsDaily
            Settings.goalNudges = granted && wantsGoals
            self?.goNext()
        }
    }

    // MARK: 5. Memories

    private func memories() -> NSView {
        permissionRows = []
        let row = NSStackView()
        row.spacing = 16
        row.alignment = .top
        let items: [(String, String, Selector, () -> PhotoSource.Access)] = [
            ("photo.on.rectangle.angled", "photos you took", #selector(allowPhotos(_:)), { PhotoSource.access }),
            ("mappin.and.ellipse", "where you were", #selector(allowLocation(_:)), { Self.locationAccess }),
            ("calendar", "what was on\nyour calendar", #selector(allowCalendar(_:)), { CalendarSource.access }),
        ]
        var tiles: [NSView] = []
        for (symbol, caption, action, access) in items {
            let col = NSStackView()
            col.orientation = .vertical
            col.spacing = 12
            let tile = Tile(symbol: symbol, caption: caption)
            col.addArrangedSubview(sized(tile, 150, 120))
            let b = PillButton("allow", .secondary, target: self, action: action)
            col.addArrangedSubview(b)
            row.addArrangedSubview(col)
            permissionRows.append((b, access))
            tiles.append(col)
        }
        let v = page(visual: centered(row, 3 * 150 + 2 * 16),
                     title: "Memories, if you want them",
                     body: "writing about a day? \(Settings.appName) can show the photos you took, where you went and what was on your calendar, so you can drop them into the note. it only looks when you open Memories, and nothing gets uploaded.",
                     buttons: [next()])
        refreshPermissions()
        popIn(tiles)
        return v
    }

    private static var locationAccess: PhotoSource.Access {
        switch CLLocationManager().authorizationStatus {
        case .notDetermined: return .ask
        case .denied, .restricted: return .denied
        default: return .allowed
        }
    }

    private func refreshPermissions() {
        for (button, access) in permissionRows {
            switch access() {
            case .allowed: button.title = "✓ on"; button.isEnabled = false
            case .denied: button.title = "off in System Settings"; button.isEnabled = true
            case .ask: button.title = "allow"; button.isEnabled = true
            }
            button.invalidateIntrinsicContentSize()
            button.needsDisplay = true
        }
    }

    @objc private func allowPhotos(_ sender: Any?) {
        if PhotoSource.access == .denied { openPrivacy("Privacy_Photos"); return }
        PhotoSource.requestAccess { [weak self] in self?.refreshPermissions() }
    }

    @objc private func allowCalendar(_ sender: Any?) {
        if CalendarSource.access == .denied { openPrivacy("Privacy_Calendars"); return }
        CalendarSource.requestAccess { [weak self] in self?.refreshPermissions() }
    }

    @objc private func allowLocation(_ sender: Any?) {
        if Self.locationAccess == .denied { openPrivacy("Privacy_LocationServices"); return }
        let watch = LocationWatch { [weak self] in self?.refreshPermissions() }
        let manager = CLLocationManager()
        manager.delegate = watch
        location = manager
        locationWatch = watch
        manager.requestWhenInUseAuthorization()
    }

    private func openPrivacy(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(url) }
    }

    // MARK: 6. Ready

    private func ready() -> NSView {
        let write = ChoiceCard(symbol: "pencil.line", title: "just start writing",
                               caption: "the page is right there. figure the rest out as you go.")
        write.target = self
        write.action = #selector(startWriting)
        let tour = ChoiceCard(symbol: "sparkles", title: "show me around",
                              caption: "a 5-min tour. you try everything for real, in your journal.")
        tour.target = self
        tour.action = #selector(startTour)
        tour.isSelected = true
        let row = NSStackView(views: [sized(write, 260, 210), sized(tour, 260, 210)])
        row.spacing = 18
        // For people who only want the page: no counts, streaks or linked notes (Settings › Writing).
        let quiet = NSButton(checkboxWithTitle: "keep the page quiet: no word counts, streaks or extras", target: self, action: #selector(toggleQuiet(_:)))
        quiet.attributedTitle = NSAttributedString(string: quiet.title, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: Theme.secondary,
        ])
        quiet.state = Settings.quietPage ? .on : .off
        let choices = NSStackView(views: [row, quiet])
        choices.orientation = .vertical
        choices.spacing = 16
        let v = page(visual: centered(choices, 538),
                     title: "you're in.",
                     body: "honestly, writing is the whole app. but there's a bunch of cool stuff hiding in here if you want the tour.",
                     extra: [Onboarding.body("the tour lives in the Help menu. leave whenever, pick it up from any chapter, and at the end you can bin anything you made in it.",
                                             size: 12, color: Theme.tertiary, width: 460)],
                     buttons: [])
        popIn([write, tour])
        return v
    }

    @objc private func toggleQuiet(_ sender: NSButton) { Settings.quietPage = sender.state == .on }
    @objc private func startWriting() { finish(.write) }
    @objc private func startTour() { finish(.tour) }

    private func finish(_ choice: Finish) {
        Settings.onboarded = true
        timers.forEach { $0.invalidate() }
        let done = onFinish
        let folder = Settings.folder
        window?.orderOut(nil)
        Self.current = nil
        done(choice, folder)
    }
}

/// Tells the welcome when Location's permission changes.
private final class LocationWatch: NSObject, CLLocationManagerDelegate {
    let changed: @MainActor () -> Void
    init(_ changed: @escaping @MainActor () -> Void) { self.changed = changed }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.changed() } }
    }
}

/// A rounded square with a big symbol and a caption.
final class Tile: NSView {
    private let icon: NSImageView
    init(symbol: String, caption: String) {
        icon = Onboarding.symbol(symbol, size: 34, weight: .light)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 22
        layer?.cornerCurve = .continuous
        let text = NSTextField(labelWithString: caption)
        text.font = .systemFont(ofSize: 13, weight: .medium)
        text.textColor = Theme.text
        text.alignment = .center
        text.maximumNumberOfLines = 2
        // The icon sits at the same height in every tile and the label hangs from just under it, so first
        // lines line up across a row whether a label takes one line or two. The pair is centered as if
        // every label took two lines.
        icon.translatesAutoresizingMaskIntoConstraints = false
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        addSubview(text)
        let iconBox: CGFloat = 40, gap: CGFloat = 12, twoLines: CGFloat = 34
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -(gap + twoLines) / 2),
            text.centerXAnchor.constraint(equalTo: centerXAnchor),
            text.topAnchor.constraint(equalTo: icon.centerYAnchor, constant: iconBox / 2 + gap),
            text.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -16),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.card.cgColor
        layer?.borderColor = Theme.cardBorder.cgColor
        layer?.borderWidth = 1
    }
    func bounce() { icon.addSymbolEffect(.bounce, options: .nonRepeating) }
}

/// A big clickable card: symbol, title, caption; outlined when selected.
final class ChoiceCard: NSControl {
    var represented: URL?
    var isSelected = false { didSet { needsDisplay = true } }
    var caption: String { get { captionField.stringValue } set { captionField.stringValue = newValue } }
    /// A folder path: one line, shortened in the middle.
    var isPath = false {
        didSet {
            captionField.maximumNumberOfLines = isPath ? 1 : 3
            captionField.lineBreakMode = isPath ? .byTruncatingMiddle : .byWordWrapping
        }
    }
    private let captionField: NSTextField
    private var hovering = false { didSet { needsDisplay = true } }

    init(symbol: String, title: String, caption: String) {
        captionField = NSTextField(wrappingLabelWithString: caption)
        captionField.isSelectable = false
        super.init(frame: .zero)
        let icon = Onboarding.symbol(symbol, size: 30, weight: .light)
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 16, weight: .semibold)
        t.textColor = Theme.text
        captionField.font = .systemFont(ofSize: 12.5)
        captionField.textColor = Theme.secondary
        captionField.alignment = .center
        captionField.preferredMaxLayoutWidth = 200
        captionField.maximumNumberOfLines = 3
        let stack = NSStackView(views: [icon, t, captionField])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.setCustomSpacing(14, after: icon)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -28),
        ])
        wantsLayer = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    /// The whole card is one target: clicks and the cursor never reach the labels inside.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) != nil ? self : nil }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { sendAction(action, to: target) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: r, xRadius: 20, yRadius: 20)
        Theme.card.setFill()
        path.fill()
        if hovering { Theme.hover.withAlphaComponent(0.03).setFill(); path.fill() }
        (isSelected ? Theme.text : hovering ? Theme.tertiary : Theme.cardBorder).setStroke()
        path.lineWidth = isSelected ? 2 : 1
        path.stroke()
    }
}

/// A desktop-ish gradient with a Unspool notification sliding in, again and again.
final class BannerScene: NSView {
    private let banner = NSView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        banner.frame = NSRect(x: 0, y: 0, width: 360, height: 72)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        let g = CAGradientLayer()
        g.colors = [NSColor(srgbHex: 0xF6D6C8).cgColor, NSColor(srgbHex: 0xC9C6F2).cgColor, NSColor(srgbHex: 0x9FC3E8).cgColor]
        g.startPoint = CGPoint(x: 0, y: 1)
        g.endPoint = CGPoint(x: 1, y: 0)
        g.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(g)
        gradient = g

        let glass = NSVisualEffectView()
        glass.material = .popover
        glass.blendingMode = .withinWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 18
        glass.layer?.cornerCurve = .continuous
        glass.layer?.masksToBounds = true
        glass.frame = NSRect(x: 0, y: 0, width: 360, height: 72)
        glass.autoresizingMask = [.width, .height]
        banner.addSubview(glass)
        banner.wantsLayer = true
        banner.shadow = NSShadow()
        banner.layer?.shadowOpacity = 0.18
        banner.layer?.shadowRadius = 12

        let icon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        icon.frame = NSRect(x: 12, y: 16, width: 40, height: 40)
        banner.addSubview(icon)
        let title = NSTextField(labelWithString: "Write today?")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.frame = NSRect(x: 62, y: 38, width: 230, height: 18)
        banner.addSubview(title)
        let body = NSTextField(labelWithString: "Keep your 12-day streak going. One line counts.")
        body.font = .systemFont(ofSize: 12.5)
        body.textColor = .secondaryLabelColor
        body.frame = NSRect(x: 62, y: 18, width: 290, height: 18)
        body.lineBreakMode = .byTruncatingTail
        banner.addSubview(body)
        let time = NSTextField(labelWithString: "now")
        time.font = .systemFont(ofSize: 11.5)
        time.textColor = .tertiaryLabelColor
        time.alignment = .right
        time.frame = NSRect(x: 300, y: 39, width: 48, height: 16)
        banner.addSubview(time)
        addSubview(banner)
    }
    required init?(coder: NSCoder) { fatalError() }
    private var gradient: CAGradientLayer?

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient?.frame = bounds
        CATransaction.commit()
        let f = NSRect(x: bounds.width - 360 - 16, y: bounds.height - 72 - 16, width: 360, height: 72)
        if banner.frame != f { banner.frame = f }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { slide() }
    }

    /// Off-screen for a beat, slides in from the right, holds, slides out: one animation that repeats
    /// forever, so there's no gap between rounds where the banner could pop back into view.
    private func slide() {
        guard let layer = banner.layer else { return }
        let total = 4.6
        let a = CAKeyframeAnimation(keyPath: "transform.translation.x")
        a.values = [420, 420, 0, 0, 420, 420]
        a.keyTimes = [0, 0.4 / total, 0.88 / total, 3.68 / total, 4.2 / total, 1].map { NSNumber(value: $0) }
        a.timingFunctions = [.init(name: .linear), .init(controlPoints: 0.2, 0.9, 0.25, 1), .init(name: .linear),
                             .init(name: .easeIn), .init(name: .linear)]
        a.duration = total
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        layer.add(a, forKey: "slide")
    }
}

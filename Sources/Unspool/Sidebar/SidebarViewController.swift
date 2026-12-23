import AppKit
import UnspoolCore

/// History, laid out like the iPhone's home: search, Journal | People | Habits, the list grouped by
/// day, and at the bottom a chart that ‹ › switches between words, mood and each habit.
@MainActor
final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    static let width: CGFloat = 300

    let model: AppModel
    weak var host: MainWindowController?

    private let chart = ContributionChartView()
    private let chartLabel = NSTextField(labelWithString: "")
    /// "Journal ⌄": the chart's name, a menu of every chart (Habits and Measures in submenus).
    private let chartTitle = BarButton("Journal", trailingSymbol: "chevron.down", target: nil, action: nil)
    /// "yyyy-MM-dd" → the moods logged that day, by name.
    private var moodNames: [String: [String]] = [:]
    private let kindControl = NSSegmentedControl(labels: ["Journal", "People", "Goals"], trackingMode: .selectOne, target: nil, action: nil)
    private let sortPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let filterChip = BarButton("", target: nil, action: nil)
    /// "#work ✕" while the list is filtered to one tag.
    private let tagChip = BarButton("", target: nil, action: nil)
    /// Filters the list by a tag (a menu of every tag).
    private let tagButton = BarButton("Filter", leadingSymbol: "line.3.horizontal.decrease", target: nil, action: nil)
    private let newHabitButton = BarButton("New Goal", leadingSymbol: "plus", target: nil, action: nil)
    private let table = SidebarTable()
    /// Names and previews match at once; whole notes are searched on disk (nothing kept in memory).
    private let search = NSSearchField()
    private var query = ""
    private var textHits: Set<URL> = []
    private var searchTask: Task<Void, Never>?
    private let emptyLabel = NSTextField(labelWithString: "")

    /// The list: day headers (when sorted by a date) followed by that day's entries.
    private enum Row {
        case header(title: String, detail: String)
        case entry(EntryMeta)
        /// The open note before its first word: listed like Apple Notes' "New Note", though no
        /// file exists yet (left empty, it simply goes away).
        case draft(name: String, started: Date)
        var isDraft: Bool { if case .draft = self { true } else { false } }
        var entry: EntryMeta? { if case .entry(let m) = self { m } else { nil } }
        var isHeader: Bool { if case .header = self { true } else { false } }
    }
    private var rows: [Row] = []
    private var mentionCounts: [String: Int] = [:]
    private var filter: ClosedRange<Date>?
    private var filterAnchor: Date?
    private var syncingSelection = false

    private enum Mode { case journal, people, habits }
    private var mode: Mode { [.journal, .people, .habits][max(0, min(2, kindControl.selectedSegment))] }
    /// The tag the list is filtered to (any kind of note); nil for no filter.
    private var selectedTag: String?
    /// "pinned", or one of `Vault.contentKinds` ("photos", "places", …): only notes with that in them.
    private var contentFilter: String?

    var kind: EntryKind { mode == .people ? .person : mode == .habits ? .habit : .journal }

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = BackgroundView()
        root.color = Theme.sidebarBackground
        root.arrowCursor = true

        let inner = Self.width - 32
        chart.translatesAutoresizingMaskIntoConstraints = false
        chart.onHover = { [weak self] day in self?.updateChartLabel(hover: day) }
        chart.onSelect = { [weak self] day, extend, square in self?.chartClicked(day, extend: extend, square: square) }

        chartLabel.font = NSFont.systemFont(ofSize: 11)
        chartLabel.textColor = Theme.secondary
        chartLabel.lineBreakMode = .byTruncatingTail
        chartTitle.fontSize = 12
        chartTitle.target = self
        chartTitle.action = #selector(showChartMenu(_:))
        chartTitle.toolTip = "Show another chart"


        search.placeholderString = "Search every note"
        search.controlSize = .large
        search.font = NSFont.systemFont(ofSize: 13)
        search.sendsSearchStringImmediately = false
        search.sendsWholeSearchString = false
        search.target = self
        search.action = #selector(searchChanged(_:))
        search.translatesAutoresizingMaskIntoConstraints = false

        kindControl.selectedSegment = 0
        kindControl.controlSize = .regular
        kindControl.target = self
        kindControl.action = #selector(kindChanged(_:))
        kindControl.segmentDistribution = .fillEqually

        sortPopup.controlSize = .small
        sortPopup.font = NSFont.systemFont(ofSize: 11)
        sortPopup.isBordered = false
        for (title, key) in [("Last edited", "updated"), ("Created", "created"), ("Name", "name")] {
            sortPopup.addItem(withTitle: title)
            sortPopup.lastItem?.representedObject = key
        }
        sortPopup.selectItem(at: ["updated", "created", "name"].firstIndex(of: Settings.sort) ?? 0)
        sortPopup.target = self
        sortPopup.action = #selector(sortChanged(_:))

        filterChip.fontSize = 11
        filterChip.target = self
        filterChip.action = #selector(clearFilter(_:))
        filterChip.toolTip = "Clear date filter"
        filterChip.isHidden = true

        tagChip.fontSize = 11
        tagChip.target = self
        tagChip.action = #selector(clearTag(_:))
        tagChip.toolTip = "Show every note"
        tagChip.isHidden = true
        tagButton.fontSize = 11
        tagButton.target = self
        tagButton.action = #selector(showTagMenu(_:))
        tagButton.toolTip = "Show notes with a tag (or type #tag in search)"
        newHabitButton.fontSize = 11
        newHabitButton.target = self
        newHabitButton.action = #selector(newHabitClicked(_:))
        newHabitButton.isHidden = true

        let controls = NSStackView(views: [sortPopup, newHabitButton, NSView(), tagChip, filterChip, tagButton])
        controls.orientation = .horizontal
        controls.heightAnchor.constraint(equalToConstant: 22).isActive = true

        let column = NSTableColumn(identifier: .init("entry"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 52
        table.floatsGroupRows = true
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))
        let menu = NSMenu()
        menu.delegate = self
        table.contextMenu = menu

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = NSFont.systemFont(ofSize: 12)
        emptyLabel.textColor = Theme.secondary
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        // Search and the tabs on top, the list in between, the chart and streak pinned at the bottom.
        let header = NSStackView(views: [search, kindControl, controls])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 10
        header.setCustomSpacing(14, after: search)
        header.setCustomSpacing(6, after: kindControl)
        header.translatesAutoresizingMaskIntoConstraints = false

        let chartHeader = NSStackView(views: [chartTitle, NSView()])
        chartHeader.orientation = .horizontal
        chartHeader.spacing = 0
        chartHeader.alignment = .centerY
        chartHeader.edgeInsets = NSEdgeInsets(top: 0, left: -5, bottom: 0, right: 0)
        chartHeader.widthAnchor.constraint(equalToConstant: inner).isActive = true
        let footer = NSStackView(views: [chartHeader, chart, chartLabel])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 6
        footer.setCustomSpacing(4, after: chartHeader)
        footer.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(header)
        root.addSubview(scroll)
        root.addSubview(footer)
        root.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            // Below the window's toolbar.
            header.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            search.widthAnchor.constraint(equalToConstant: inner),
            chart.widthAnchor.constraint(equalToConstant: inner),
            chart.heightAnchor.constraint(equalToConstant: ContributionChartView.height(forWidth: inner)),
            kindControl.widthAnchor.constraint(equalToConstant: inner),
            chartLabel.widthAnchor.constraint(equalToConstant: inner),
            controls.widthAnchor.constraint(equalToConstant: inner),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -10),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            emptyLabel.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 24),
            emptyLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            emptyLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
        ])
        view = root
        reload()
    }

    // MARK: Data

    func reload() {
        guard isViewLoaded else { return }
        let vault = model.vault
        reloadChart()

        mentionCounts = [:]
        for e in vault.entries { for key in e.links { mentionCounts[key, default: 0] += 1 } }

        let habits = mode == .habits
        sortPopup.isHidden = habits
        newHabitButton.isHidden = !habits
        tagButton.isHidden = habits || selectedTag != nil || contentFilter != nil
        tagChip.isHidden = habits || (selectedTag == nil && contentFilter == nil)

        var list: [EntryMeta]
        if !habits, let tag = selectedTag {
            list = vault.entries(tagged: tag).filter { $0.kind != .habit }
        } else {
            list = vault.entries.filter { $0.kind == kind }
        }
        if let filter {
            list = list.filter { filter.contains($0.created) || filter.contains($0.updated) }
        }
        if !habits, let c = contentFilter {
            list = list.filter { c == "pinned" ? $0.pinned : $0.contents.contains(c) }
        }
        if let prefix = tagQuery {
            // "#gy" in search: notes with a tag starting that way.
            list = list.filter { $0.tagKeysWithParents.contains { $0.hasPrefix(prefix) } }
        } else if !query.isEmpty {
            let words = TextSearch.words(query)
            list = list.filter { m in
                textHits.contains(m.url) || words.allSatisfy { w in
                    TextSearch.words(m.name + " " + m.preview).contains { $0.hasPrefix(w) }
                }
            }
        }
        switch Settings.sort {
        case "created": list.sort { $0.created > $1.created }
        case "name": list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        default: list.sort { $0.updated > $1.updated }
        }
        if habits {
            list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            rows = list.map { .entry($0) }
        } else {
            // Pinned notes sit in their own group on top (unless that's all the list shows).
            let pinned = contentFilter == "pinned" ? [] : list.filter(\.pinned)
            rows = Self.group(pinned.isEmpty ? list : list.filter { !$0.pinned }, by: Settings.sort, log: mode == .journal ? model.activity.log : nil)
            if !pinned.isEmpty { rows.insert(contentsOf: [.header(title: "Pinned", detail: "")] + pinned.map { .entry($0) }, at: 0) }
        }
        if let open = host?.editor.entry, open.url == nil, open.kind == kind, !habits,
           query.isEmpty, filter == nil, selectedTag == nil {
            let draft = Row.draft(name: open.name, started: open.started)
            if Settings.sort == "name" {
                rows.insert(draft, at: 0)
            } else if case .header(let title, _) = rows.first, title == "Today" {
                rows.insert(draft, at: 1)
            } else {
                let words = mode == .journal ? model.activity.log.words(on: Date()) : 0
                rows.insert(contentsOf: [.header(title: "Today", detail: words == 0 ? "" : words == 1 ? "1 word" : "\(words.formatted()) words"), draft], at: 0)
            }
        }
        table.reloadData()

        if rows.isEmpty {
            emptyLabel.stringValue = !query.isEmpty ? "No notes match “\(query)”."
                : filter != nil ? "Nothing written then."
                : selectedTag != nil ? "No notes with this tag anymore."
                : habits ? "No goals yet. Try “Gym 3 a week”,\n“Read 24 books this year” or “Weight 70 kg”."
                : kind == .person ? "No people yet. Type @ and a name in a note,\nor press ⌘⇧N." : "Nothing here yet. Write on the left;\nit saves as you go."
            emptyLabel.isHidden = false
        } else {
            emptyLabel.isHidden = true
        }
        // Nothing to sort or filter yet: no sort menu, and Tags only once there are tags.
        let nothingYet = rows.isEmpty && query.isEmpty && filter == nil && selectedTag == nil
        sortPopup.isHidden = habits || nothingYet
        tagButton.isHidden = habits || selectedTag != nil || contentFilter != nil || nothingYet
            || (vault.tagCounts().isEmpty && !vault.entries.contains { !$0.contents.isEmpty || $0.pinned })
        syncSelection()
    }

    /// Highlights the open entry without re-opening it.
    /// Brings row `i` into view along with its day header, which otherwise sticks to the top
    /// over the row's name.
    private func reveal(_ i: Int) {
        table.scrollRowToVisible(i)
        if i > 0, rows[i - 1].isHeader { table.scrollRowToVisible(i - 1) }
    }

    func syncSelection() {
        guard isViewLoaded else { return }
        syncingSelection = true
        defer { syncingSelection = false }
        if host?.editor.entry.url == nil, let i = rows.firstIndex(where: \.isDraft) {
            table.selectRowIndexes([i], byExtendingSelection: false)
            reveal(i)
        } else if let url = host?.editor.entry.url, let i = rows.firstIndex(where: { $0.entry?.url == url }) {
            table.selectRowIndexes([i], byExtendingSelection: false)
            reveal(i)
        } else {
            table.deselectAll(nil)
        }
    }

    func show(kind: EntryKind) {
        // Filtered to a tag: opening a note from the list keeps you there.
        guard isViewLoaded, selectedTag == nil else { syncSelection(); return }
        // Same tab: still rebuilt, so a new note's row comes and goes with it.
        guard self.kind != kind else { reload(); return }
        kindControl.selectedSegment = kind == .person ? 1 : kind == .habit ? 2 : 0
        reload()
    }

    // MARK: Chart

    private var habitEntries: [EntryMeta] {
        model.vault.entries.filter { $0.kind == .habit }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Journal, Mood, then each habit, in the order ‹ › steps through them.
    private var chartViews: [String] { ["journal", "mood"] + habitEntries.map { "habit:" + $0.name } }

    private var chartView: String {
        let v = Settings.chartView
        return chartViews.contains(v) ? v : "journal"
    }

    /// A habit you log numbers for (`#weight 72.4 kg`, or a goal like `goal: 70 kg`): drawn as a line.
    private func isMeasured(_ meta: EntryMeta, tag: String) -> Bool { Habit.isMeasured(meta, in: model.vault.entries) }

    /// The habit on the chart, with its tag.
    private var chartHabit: (meta: EntryMeta, tag: String)? {
        guard chartView.hasPrefix("habit:") else { return nil }
        let name = String(chartView.dropFirst(6))
        guard let meta = habitEntries.first(where: { $0.name == name }), let tag = Habit.tag(forName: name) else { return nil }
        return (meta, tag)
    }

    private func reloadChart() {
        let entries = model.vault.entries
        chart.log = model.activity.log
        moodNames = [:]
        for e in entries where e.kind == .journal {
            for t in e.tags { if let s = MoodScale.step(forTag: t) { moodNames[ActivityLog.dayKey(e.created), default: []].append(s.name) } }
        }
        switch chartView {
        case "journal":
            chart.style = .words
            chartTitle.label = "Journal"
        case "mood":
            chart.style = .mood(MoodScale.days(in: entries).mapValues { $0.reduce(0, +) / Double($0.count) })
            chartTitle.label = "Mood"
        default:
            if let habit = chartHabit {
                if isMeasured(habit.meta, tag: habit.tag) {
                    chart.style = .line(Measures.series(tag: habit.tag, in: entries).mapValues(\.value),
                                        goal: habit.meta.goal.flatMap(MeasureGoal.parse)?.target)
                } else {
                    chart.style = .habit(Habit.days(tag: habit.tag, in: entries))
                }
                chartTitle.label = habit.meta.name
            }
        }
        updateChartLabel(hover: nil)
    }

    /// Journal, Mood, then Habits ▸ and Measures ▸, the current one checked.
    @objc private func showChartMenu(_ sender: Any?) {
        let menu = NSMenu()
        func item(_ title: String, _ view: String) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: #selector(chartPicked(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = view
            i.state = view == chartView ? .on : .off
            return i
        }
        menu.addItem(item("Journal", "journal"))
        menu.addItem(item("Mood", "mood"))
        let habits = habitEntries
        var ticked: [NSMenuItem] = [], measured: [NSMenuItem] = []
        for h in habits {
            guard let tag = Habit.tag(forName: h.name) else { continue }
            let i = item(h.name, "habit:" + h.name)
            if isMeasured(h, tag: tag) { measured.append(i) } else { ticked.append(i) }
        }
        for (title, items) in [("Goals", ticked), ("Measures", measured)] where !items.isEmpty {
            let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            items.forEach(sub.addItem)
            parent.submenu = sub
            if items.contains(where: { $0.state == .on }) { parent.state = .on }
            menu.addItem(parent)
        }
        menu.addItem(.separator())
        if let habit = chartHabit {
            let open = NSMenuItem(title: "Open \(habit.meta.name)", action: #selector(openChartHabit(_:)), keyEquivalent: "")
            open.target = self
            menu.addItem(open)
        }
        let new = NSMenuItem(title: "New Goal…", action: #selector(newHabitClicked(_:)), keyEquivalent: "")
        new.target = self
        menu.addItem(new)
        menu.addItem(.separator())
        for (title, symbol, action) in [("Calendar", "calendar", #selector(MainWindowController.showCalendar(_:))),
                                        ("Map", "map", #selector(MainWindowController.showMap(_:))),
                                        ("All Attachments", "square.grid.2x2", #selector(MainWindowController.showAttachments(_:)))] {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = host
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(i)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: chartTitle.bounds.maxY + 4), in: chartTitle)
    }

    @objc private func chartPicked(_ sender: NSMenuItem) {
        guard let view = sender.representedObject as? String else { return }
        Settings.chartView = view
        reloadChart()
    }

    @objc private func openChartHabit(_ sender: Any?) {
        if let habit = chartHabit { host?.editor.open(habit.meta) }
    }

    /// Journal: filter the list to the day. Mood: a menu to log one. Habit: tick or untick it.
    private func chartClicked(_ day: Date, extend: Bool, square: NSRect) {
        switch chartView {
        case "journal": selectDay(day, extend: extend)
        case "mood": showMoodMenu(for: day, at: square)
        default:
            guard let habit = chartHabit else { return }
            if isMeasured(habit.meta, tag: habit.tag) {
                let series = Measures.series(tag: habit.tag, in: model.vault.entries)
                let unit = habit.meta.goal.flatMap(MeasureGoal.parse)?.unit ?? series[series.keys.sorted().last ?? ""]?.unit
                host?.showMeasurePrompt(habit.meta, tag: habit.tag, day: day, current: series[ActivityLog.dayKey(day)], unit: unit)
                return
            }
            let done = host?.toggleTag(habit.tag, on: day) ?? false
            let date = day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            chartLabel.stringValue = "\(date) · " + (done ? "done ✓" : "not done")
        }
    }

    private func showMoodMenu(for day: Date, at square: NSRect) {
        let logged = Set(moodNames[ActivityLog.dayKey(day)] ?? [])
        let menu = NSMenu()
        let title = NSMenuItem(title: day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()), action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        for step in MoodScale.steps.reversed() {
            let item = NSMenuItem(title: step.name, action: #selector(moodPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = (step.name, day)
            item.state = logged.contains(step.name) ? .on : .off
            item.image = Self.moodDot(step.valence)
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: square.minX, y: square.maxY + 2), in: chart)
    }

    private static func moodDot(_ valence: Double) -> NSImage {
        NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in
            Theme.moodColor(valence).setFill()
            NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 2, yRadius: 2).fill()
            return true
        }
    }

    @objc private func moodPicked(_ sender: NSMenuItem) {
        guard let (name, day) = sender.representedObject as? (String, Date) else { return }
        host?.toggleMood(name, on: day)
    }

    /// Opens a habit: its note, its chart, and the Habits tab.
    func showHabit(_ meta: EntryMeta) {
        guard isViewLoaded else { return }
        Settings.chartView = "habit:" + meta.name
        selectedTag = nil
        kindControl.selectedSegment = 2
        reload()
        host?.editor.open(meta)
    }

    @objc private func newHabitClicked(_ sender: Any?) { host?.showHabitPrompt() }

    private func habitSummary(_ meta: EntryMeta, days: Set<String>, short: Bool = false) -> String {
        Habit.summary(for: meta, in: model.vault.entries, short: short)
    }

    private func updateChartLabel(hover: Date?) {
        let date = hover?.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        if chartView == "mood" {
            if let hover, let date {
                let names = moodNames[ActivityLog.dayKey(hover)] ?? []
                chartLabel.stringValue = names.isEmpty ? "\(date) · click to log a mood" : "\(date) · " + names.joined(separator: ", ")
                return
            }
            let cal = Calendar.current
            let recent = (0..<30).compactMap { i -> [Double]? in
                let d = cal.date(byAdding: .day, value: -i, to: Date())!
                return MoodScale.days(in: model.vault.entries)[ActivityLog.dayKey(d)]
            }
            if recent.isEmpty {
                chartLabel.stringValue = "Click a day to log how it felt"
            } else {
                let avg = recent.map { $0.reduce(0, +) / Double($0.count) }.reduce(0, +) / Double(recent.count)
                chartLabel.stringValue = "Last 30 days: mostly \(MoodScale.nearest(avg).lowercased()) · \(recent.count) logged"
            }
            return
        }
        if let habit = chartHabit, isMeasured(habit.meta, tag: habit.tag) {
            let series = Measures.series(tag: habit.tag, in: model.vault.entries)
            if let hover, let date {
                chartLabel.stringValue = "\(date) · " + (series[ActivityLog.dayKey(hover)]?.text ?? "click to log")
                return
            }
            chartLabel.stringValue = MeasureGoal.summary(series, goal: habit.meta.goal.flatMap(MeasureGoal.parse))
            return
        }
        if let habit = chartHabit {
            let days = Habit.days(tag: habit.tag, in: model.vault.entries)
            if let hover, let date {
                chartLabel.stringValue = "\(date) · " + (days.contains(ActivityLog.dayKey(hover)) ? "done ✓" : "click to tick")
                return
            }
            chartLabel.stringValue = days.isEmpty && habit.meta.goal == nil ? "Click a day to tick it, or write #\(habit.tag)"
                : habitSummary(habit.meta, days: days)
            return
        }
        let log = model.activity.log
        if let hover {
            let w = log.words(on: hover)
            let date = hover.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            chartLabel.stringValue = w == 0 ? "\(date) · nothing" : "\(date) · \(w.formatted()) words"
            return
        }
        let streak = log.streak()
        let today = log.words(on: Date())
        var parts = !Settings.showStreaks ? [] : [streak == 0 ? (today == 0 ? "Write today to start a streak" : "Streak starts today") : "\(streak)-day streak"]
        if today > 0 { parts.append("\(today.formatted()) words today") }
        chartLabel.stringValue = parts.joined(separator: " · ")
    }

    // MARK: Filter

    private func selectDay(_ day: Date, extend: Bool) {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        if extend, let anchor = filterAnchor {
            let lo = min(anchor, start), hi = max(anchor, start)
            filter = lo...cal.date(byAdding: .second, value: 86_399, to: hi)!
        } else if let f = filter, filterAnchor == start, f.lowerBound == start {
            clearFilter(nil)
            return
        } else {
            filterAnchor = start
            filter = start...cal.date(byAdding: .second, value: 86_399, to: start)!
        }
        chart.selection = filter
        let fmt = Date.FormatStyle().month(.abbreviated).day()
        if let f = filter {
            let a = f.lowerBound.formatted(fmt), b = f.upperBound.formatted(fmt)
            filterChip.label = (a == b ? a : "\(a) – \(b)") + "  ✕"
        }
        filterChip.isHidden = false
        reload()
    }

    @objc private func clearFilter(_ sender: Any?) {
        filter = nil
        filterAnchor = nil
        chart.selection = nil
        filterChip.isHidden = true
        reload()
    }

    @objc private func kindChanged(_ sender: Any?) { reload() }

    /// Test harness: shows tab 0, 1 or 2.
    /// The selected tab takes the accent (Settings → Appearance).
    func applyAccent() {
        kindControl.needsDisplay = true
        view.setNeedsDisplayEverywhere()
    }

    #if UNSPOOL_HARNESS
    var chartTitleButton: NSControl { chartTitle }
    var chartForTests: ContributionChartView { chart }
    #endif

    /// What the tour points at.
    var tourAnchors: (newGoal: NSView, chart: NSView, search: NSView) { (newHabitButton, chart, search) }

    /// The list row for a note (scrolled into view), for the tour to point at.
    func rowView(forNote name: String) -> NSView? {
        guard let i = rows.firstIndex(where: { if case .entry(let m) = $0 { return m.name == name }; return false }) else { return nil }
        table.scrollRowToVisible(i)
        table.layoutSubtreeIfNeeded()
        return table.rowView(atRow: i, makeIfNecessary: true)
    }

    func selectTab(_ i: Int) { kindControl.selectedSegment = i; reload() }

    // MARK: Search

    /// "#gym" typed in search, as a tag key prefix; nil for ordinary searches.
    private var tagQuery: String? {
        guard query.hasPrefix("#"), !query.contains(" "), query.count > 1 else { return nil }
        return TagParser.key(String(query.dropFirst()))
    }

    @objc private func searchChanged(_ sender: Any?) {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces)
        guard q != query else { return }
        query = q
        textHits = []
        reload()
        searchTask?.cancel()
        guard q.count >= 2, tagQuery == nil else { return }
        // Whole notes, read from disk off the main thread; a newer query cancels this one.
        let words = TextSearch.words(q)
        let urls = model.vault.entries.map(\.url)
        searchTask = Task.detached(priority: .userInitiated) {
            try? await Task.sleep(for: .milliseconds(120))
            var hits = Set<URL>()
            for url in urls {
                if Task.isCancelled { return }
                if TextSearch.fileMatches(url, words: words) { hits.insert(url) }
            }
            let found = hits
            await MainActor.run { [weak self] in
                guard let self, self.query == q, !found.isEmpty else { return }
                self.textHits = found
                self.reload()
            }
        }
    }

    /// Puts the cursor in the search field (⇧⌘F).
    func focusSearch() {
        view.window?.makeFirstResponder(search)
    }

    /// Filters the Journal list to the notes tagged `key` (⌘-click on a tag, or the Tags menu).
    func showTag(_ key: String) {
        guard isViewLoaded else { return }
        if mode == .habits { kindControl.selectedSegment = 0 }
        selectedTag = TagParser.key(key)
        contentFilter = nil
        let name = model.vault.tagCounts().first { $0.key == selectedTag }?.name ?? key
        tagChip.label = "#\(name)  ✕"
        reload()
    }

    /// The Journal list, unfiltered.
    func showTagList() {
        guard isViewLoaded else { return }
        kindControl.selectedSegment = 0
        selectedTag = nil
        reload()
    }

    /// Every tag, parents first with their children indented, and how many notes have it.
    @objc private func showTagMenu(_ sender: Any?) {
        let menu = NSMenu()
        // What's in the notes (Journal's filters), then tags.
        let notes = model.vault.entries.filter { $0.kind == kind }
        var kinds: [(String, String, String)] = []
        if notes.contains(where: \.pinned) { kinds.append(("pinned", "Pinned", "pin")) }
        let symbols = ["photos": "photo", "videos": "video", "audio": "waveform", "pdfs": "doc.richtext",
                       "places": "mappin.and.ellipse", "songs": "music.note", "moods": "face.smiling"]
        for (key, title) in Vault.contentKinds where notes.contains(where: { $0.contents.contains(key) }) {
            kinds.append((key, title, symbols[key] ?? "circle"))
        }
        for (key, title, symbol) in kinds {
            let count = notes.filter { key == "pinned" ? $0.pinned : $0.contents.contains(key) }.count
            let item = NSMenuItem(title: "", action: #selector(contentPicked(_:)), keyEquivalent: "")
            let s = NSMutableAttributedString(string: title, attributes: [.font: NSFont.menuFont(ofSize: 13)])
            s.append(NSAttributedString(string: "  \(count)", attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
            item.attributedTitle = s
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = self
            item.representedObject = key
            menu.addItem(item)
        }
        let tags = model.vault.tagCounts()
        if !kinds.isEmpty, !tags.isEmpty { menu.addItem(.separator()) }
        if tags.isEmpty, kinds.isEmpty {
            let none = NSMenuItem(title: "No tags yet. Type #topic in a note.", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for tag in tags {
            let item = NSMenuItem(title: "", action: #selector(tagPicked(_:)), keyEquivalent: "")
            let s = NSMutableAttributedString(string: "#" + (tag.depth == 0 ? tag.name : tag.leaf), attributes: [.font: NSFont.menuFont(ofSize: 13)])
            s.append(NSAttributedString(string: "  \(tag.count)", attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
            item.attributedTitle = s
            item.indentationLevel = tag.depth
            item.target = self
            item.representedObject = tag.key
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: tagButton.bounds.maxY + 4), in: tagButton)
    }

    @objc private func tagPicked(_ sender: NSMenuItem) {
        if let key = sender.representedObject as? String { showTag(key) }
    }

    @objc private func clearTag(_ sender: Any?) {
        selectedTag = nil
        contentFilter = nil
        reload()
    }

    #if UNSPOOL_HARNESS
    func listedNames() -> [String] {
        rows.map { row -> String in
            if case .header(let title, _) = row { return "[\(title)]" }
            return row.entry?.name ?? "?"
        }
    }
    #endif

    @objc private func contentPicked(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        showContent(key)
    }

    /// Only notes with photos (or videos, places, … or pinned ones).
    func showContent(_ key: String) {
        guard isViewLoaded else { return }
        if mode == .habits { kindControl.selectedSegment = 0 }
        selectedTag = nil
        contentFilter = key
        let title = key == "pinned" ? "Pinned" : Vault.contentKinds.first { $0.key == key }?.title ?? key
        tagChip.label = "\(title)  ✕"
        reload()
    }

    @objc private func sortChanged(_ sender: Any?) {
        Settings.sort = sortPopup.selectedItem?.representedObject as? String ?? "updated"
        reload()
    }

    // MARK: Grouping

    /// Sorted by a date: one header per day ("Today", "Yesterday", "Tuesday", "Mon, 1 December"),
    /// with the words written that day (journal). Sorted by name: a plain list.
    private static func group(_ list: [EntryMeta], by sort: String, log: ActivityLog?) -> [Row] {
        guard sort != "name" else { return list.map { .entry($0) } }
        let cal = Calendar.current
        var out: [Row] = []
        var lastDay: Date?
        for meta in list {
            let day = cal.startOfDay(for: sort == "created" ? meta.created : meta.updated)
            if day != lastDay {
                lastDay = day
                var detail = ""
                if let words = log?.words(on: day), words > 0 { detail = words == 1 ? "1 word" : "\(words.formatted()) words" }
                out.append(.header(title: dayTitle(day), detail: detail))
            }
            out.append(.entry(meta))
        }
        return out
    }

    static func dayTitle(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Today" }
        if cal.isDateInYesterday(day) { return "Yesterday" }
        let ago = cal.dateComponents([.day], from: day, to: cal.startOfDay(for: Date())).day ?? 99
        if ago < 7 { return day.formatted(.dateTime.weekday(.wide)) }
        if cal.component(.year, from: day) == cal.component(.year, from: Date()) {
            return day.formatted(.dateTime.weekday(.abbreviated).day().month(.wide))
        }
        return day.formatted(.dateTime.day().month(.wide).year())
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { rows[row].isHeader }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case .entry, .draft: return 52
        case .header: return row == 0 ? 26 : 38
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { !rows[row].isHeader }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if case .draft(let name, let started) = rows[row] {
            let id = NSUserInterfaceItemIdentifier("EntryRow")
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? EntryRowView ?? EntryRowView()
            cell.identifier = id
            cell.configure(title: name, date: started.formatted(date: .omitted, time: .shortened), subtitle: "New note")
            return cell
        }
        guard let meta = rows[row].entry else {
            guard case .header(let title, let detail) = rows[row] else { return nil }
            let id = NSUserInterfaceItemIdentifier("DayHeader")
            let header = tableView.makeView(withIdentifier: id, owner: nil) as? DayHeaderView ?? DayHeaderView()
            header.identifier = id
            header.configure(title: title, detail: detail)
            return header
        }
        let id = NSUserInterfaceItemIdentifier("EntryRow")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? EntryRowView ?? EntryRowView()
        cell.identifier = id
        let date = Settings.sort == "created" ? meta.created : meta.updated
        // Under a day header the time is enough.
        let stamp = Settings.sort == "name" ? Self.shortDate(date) : date.formatted(date: .omitted, time: .shortened)
        var subtitle = meta.preview.isEmpty && meta.kind == .journal ? "Empty" : meta.preview
        if meta.kind == .habit, let tag = Habit.tag(forName: meta.name) {
            let days = Habit.days(tag: tag, in: model.vault.entries)
            subtitle = "#\(tag) · " + habitSummary(meta, days: days, short: true)
            cell.configure(title: meta.name, date: days.contains(ActivityLog.dayKey(Date())) ? "today ✓" : "", subtitle: subtitle)
            return cell
        }
        if meta.kind == .person {
            let n = mentionCounts[meta.key] ?? 0
            subtitle = (n == 1 ? "1 mention" : "\(n) mentions") + (meta.preview.isEmpty ? "" : " · " + meta.preview)
        }
        cell.configure(title: meta.name, date: stamp, subtitle: subtitle)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SidebarRowView() }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncingSelection, table.selectedRow >= 0, table.selectedRow < rows.count else { return }
        guard let meta = rows[table.selectedRow].entry else { return }
        if meta.kind == .habit {
            // A habit's chart comes up with its note.
            Settings.chartView = "habit:" + meta.name
            reloadChart()
        }
        host?.editor.open(meta)
    }

    @objc private func doubleClicked(_ sender: Any?) {
        let row = table.clickedRow
        guard row >= 0, row < rows.count else { return }
        if rows[row].isDraft { host?.renameEntry(nil); return }
        guard let meta = rows[row].entry else { return }
        host?.renameEntry(meta)
    }

    static func shortDate(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        if cal.component(.year, from: d) == cal.component(.year, from: Date()) {
            return d.formatted(.dateTime.month(.abbreviated).day())
        }
        return d.formatted(.dateTime.month(.abbreviated).day().year())
    }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.contextRow
        guard row >= 0, row < rows.count, let meta = rows[row].entry else { return }
        if meta.kind == .habit {
            let item = NSMenuItem(title: meta.goal == nil ? "Set Goal…" : "Change Goal…", action: #selector(menuGoal(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = meta.url
            menu.addItem(item)
            menu.addItem(.separator())
        }
        if meta.kind != .habit {
            let pin = NSMenuItem(title: meta.pinned ? "Unpin" : "Pin to Top", action: #selector(menuPin(_:)), keyEquivalent: "")
            pin.target = self
            pin.representedObject = meta.url
            menu.addItem(pin)
        }
        for (title, action) in [("Rename…", #selector(menuRename(_:))), ("Show in Finder", #selector(menuReveal(_:))),
                                ("Move to Trash", #selector(menuTrash(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = meta.url
            menu.addItem(item)
        }
    }

    private func meta(from sender: Any?) -> EntryMeta? {
        guard let url = (sender as? NSMenuItem)?.representedObject as? URL else { return nil }
        return model.vault.entry(at: url)
    }

    @objc private func menuPin(_ sender: Any?) { if let m = meta(from: sender) { host?.setPinned(!m.pinned, meta: m) } }
    @objc private func menuRename(_ sender: Any?) { if let m = meta(from: sender) { host?.renameEntry(m) } }
    @objc private func menuReveal(_ sender: Any?) {
        if let m = meta(from: sender) { NSWorkspace.shared.activateFileViewerSelecting([m.url]) }
    }
    @objc private func menuGoal(_ sender: Any?) { if let m = meta(from: sender) { host?.showGoalPrompt(for: m) } }
    @objc private func menuTrash(_ sender: Any?) { if let m = meta(from: sender) { host?.trash(m) } }
}

/// The list, with its right-click menu opened by hand: AppKit's own way draws a blue
/// rectangle around the clicked row, which looks foreign next to the soft selection.
private final class SidebarTable: NSTableView {
    var contextMenu: NSMenu?
    /// The row the menu is for (-1 for none).
    private(set) var contextRow = -1

    override func menu(for event: NSEvent) -> NSMenu? {
        contextRow = row(at: convert(event.locationInWindow, from: nil))
        if let contextMenu { NSMenu.popUpContextMenu(contextMenu, with: event, for: self) }
        contextRow = -1
        return nil
    }
}

private final class EntryRowView: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let date = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private var titleLeading: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        title.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        title.textColor = Theme.text
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        date.font = NSFont.systemFont(ofSize: 11)
        date.textColor = Theme.secondary
        date.setContentCompressionResistancePriority(.required, for: .horizontal)
        subtitle.font = NSFont.systemFont(ofSize: 12)
        subtitle.textColor = Theme.secondary
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [title, date, subtitle] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        titleLeading = title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16)
        NSLayoutConstraint.activate([
            titleLeading,
            title.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            date.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
            date.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            date.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            subtitle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            subtitle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(title t: String, date d: String, subtitle s: String) {
        title.stringValue = t
        date.stringValue = d
        subtitle.stringValue = s.isEmpty ? " " : s
        // Line up the ink, not the text boxes: a 13 pt "D" starts further in than a 12 pt "I".
        titleLeading.constant = 16 + Self.inkInset(s, subtitle.font!) - Self.inkInset(t, title.font!)
    }

    /// How far the first letter's ink sits right of where its text starts.
    private static func inkInset(_ text: String, _ font: NSFont) -> CGFloat {
        guard let first = text.first(where: { !$0.isWhitespace }) else { return 0 }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(first), attributes: [.font: font]))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        return ink.isNull ? 0 : max(0, min(3, ink.minX))
    }
}

/// "TODAY ............ 812 words": a sticky day header.
private final class DayHeaderView: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        title.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        title.textColor = Theme.secondary
        detail.font = NSFont.systemFont(ofSize: 11)
        detail.textColor = Theme.tertiary
        for v in [title, detail] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            title.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            detail.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(title t: String, detail d: String) {
        title.attributedStringValue = NSAttributedString(string: t.uppercased(), attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: Theme.secondary, .kern: 0.6,
        ])
        detail.stringValue = d
    }
}

/// Soft gray selection instead of the accent-colored default; day headers get an opaque
/// background so rows slide under them when they stick to the top.
private final class SidebarRowView: NSTableRowView {
    override func drawBackground(in dirtyRect: NSRect) {
        if isGroupRowStyle {
            Theme.sidebarBackground.setFill()
            bounds.fill()
        } else {
            super.drawBackground(in: dirtyRect)
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        Theme.selection.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 2), xRadius: 6, yRadius: 6).fill()
    }

    override var isEmphasized: Bool { get { false } set {} }
}

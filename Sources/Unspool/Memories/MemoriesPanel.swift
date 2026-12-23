import AppKit
import UnspoolCore
import Photos

/// "On this day": photos, places, calendar and music from the open entry's date.
/// Click one to add it to the entry. Everything loads when the panel opens and is
/// released when it closes.
@MainActor
final class MemoriesPanel: NSPanel {
    var onInsertText: ((String) -> Void)?
    var onInsertPlace: ((Place) -> Void)?
    var onInsertPhoto: ((PHAsset) -> Void)?
    var onInsertSong: ((Song) -> Void)?
    var onInsertWeb: ((WebCard) -> Void)?
    var onClose: (() -> Void)?

    private var day: Date
    private let width: CGFloat = 520
    private let maxListHeight: CGFloat = 460
    private let titleLabel = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private let content = FlippedStack()
    private let photos = MemorySection("Photos")
    private let places = MemorySection("Places")
    private let calendar = MemorySection("Calendar")
    private let music = MemorySection("Playing")
    private let empty = NSTextField(labelWithString: "")
    private var header: NSView!
    private let hint = NSTextField(labelWithString: "Click to add to the entry · ← → change day · Esc to close")
    private var placeNamer: PlaceNamer?
    /// Bumped on every reload so late results from the previous day are dropped.
    private var generation = 0
    /// While macOS shows its permission dialog the panel loses focus; it must stay open.
    private var awaitingPermission = false
    private let outside = OutsideClick()

    init(day: Date) {
        self.day = Calendar.current.startOfDay(for: day)
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 200),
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
        fx.layer?.cornerRadius = 12
        fx.layer?.masksToBounds = true
        contentView = fx

        let kicker = NSTextField(labelWithString: "")
        kicker.attributedStringValue = NSAttributedString(string: "MEMORIES", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor, .kern: 0.6,
        ])
        titleLabel.font = NSFont.systemFont(ofSize: 17, weight: .semibold)
        let prev = BarButton("Previous day", symbol: "chevron.left", target: self, action: #selector(previousDay(_:)))
        let next = BarButton("Next day", symbol: "chevron.right", target: self, action: #selector(nextDay(_:)))
        let titles = NSStackView(views: [kicker, titleLabel])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 2
        let header = NSStackView(views: [titles, NSView(), prev, next])
        header.spacing = 10
        header.translatesAutoresizingMaskIntoConstraints = false
        self.header = header

        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 14
        content.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        content.translatesAutoresizingMaskIntoConstraints = false
        empty.font = NSFont.systemFont(ofSize: 13)
        empty.textColor = .secondaryLabelColor
        for v in [photos, places, calendar, music, empty] as [NSView] { content.addArrangedSubview(v) }
        for s in [photos, places, calendar, music] { s.widthAnchor.constraint(equalToConstant: width - 32).isActive = true }

        scroll.documentView = content
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.translatesAutoresizingMaskIntoConstraints = false

        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = .tertiaryLabelColor
        hint.translatesAutoresizingMaskIntoConstraints = false

        fx.addSubview(header)
        fx.addSubview(scroll)
        fx.addSubview(hint)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: fx.topAnchor, constant: Self.topInset),
            header.leadingAnchor.constraint(equalTo: fx.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: fx.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: Self.gapBelowHeader),
            scroll.leadingAnchor.constraint(equalTo: fx.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: fx.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -Self.gapAboveHint),
            content.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            hint.leadingAnchor.constraint(equalTo: fx.leadingAnchor, constant: 16),
            hint.bottomAnchor.constraint(equalTo: fx.bottomAnchor, constant: -Self.bottomInset),
        ])
    }

    private static let topInset: CGFloat = 14, gapBelowHeader: CGFloat = 12, gapAboveHint: CGFloat = 10, bottomInset: CGFloat = 12

    override var canBecomeKey: Bool { true }

    func show(over parent: NSWindow) {
        let pf = parent.frame
        setFrameOrigin(NSPoint(x: pf.midX - width / 2, y: pf.maxY - 120 - frame.height))
        parent.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil)
        outside.start(for: self) { [weak self] in
            guard let self, !self.awaitingPermission else { return }
            self.dismiss()
        }
        reload()
    }

    func dismiss() {
        outside.stop()
        generation += 1
        placeNamer?.cancel()
        placeNamer = nil
        parent?.removeChildWindow(self)
        orderOut(nil)
        onClose?()
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }
    override func resignKey() {
        super.resignKey()
        if isVisible, !awaitingPermission { dismiss() }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: dismiss()
        case 123: previousDay(nil)
        case 124: nextDay(nil)
        default: super.keyDown(with: event)
        }
    }

    /// Asks macOS for access, keeps the panel open meanwhile, then reloads in place.
    private func ask(_ request: (@escaping @MainActor () -> Void) -> Void) {
        awaitingPermission = true
        request { [weak self] in
            guard let self else { return }
            self.awaitingPermission = false
            if let parent = self.parent { self.makeKeyAndOrderFront(nil); _ = parent }
            self.reload()
        }
    }

    @objc private func previousDay(_ sender: Any?) { move(by: -1) }
    @objc private func nextDay(_ sender: Any?) { move(by: 1) }

    private func move(by days: Int) {
        guard let d = Calendar.current.date(byAdding: .day, value: days, to: day), d <= Date() else { return }
        day = d
        reload()
    }

    // MARK: Loading

    private func reload() {
        generation += 1
        let gen = generation
        placeNamer?.cancel()
        placeNamer = nil
        let cal = Calendar.current
        titleLabel.stringValue = cal.isDateInToday(day) ? "Today"
            : cal.isDateInYesterday(day) ? "Yesterday" : day.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        let interval = DateInterval(start: day, end: cal.date(byAdding: .day, value: 1, to: day)!)
        loadPhotos(interval, gen)
        loadCalendar(interval)
        loadMusic(interval, gen)
        relayout()
    }

    private func loadPhotos(_ interval: DateInterval, _ gen: Int) {
        places.setRows([])
        switch PhotoSource.access {
        case .ask:
            photos.setRows([MemoryRow(symbol: "photo.on.rectangle", title: "Show photos from this day",
                                      detail: "Uses your Photos library (with iCloud Photos, that includes your iPhone)") { [weak self] in
                self?.ask(PhotoSource.requestAccess)
            }])
        case .denied:
            photos.setRows([MemoryRow(symbol: "lock", title: "Photos access is off",
                                      detail: "Turn it on in System Settings › Privacy & Security › Photos") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!)
            }])
        case .allowed:
            let assets = PhotoSource.photos(in: interval)
            guard !assets.isEmpty else { photos.setRows([]); return }
            let strip = PhotoStrip(assets: assets) { [weak self] asset in self?.onInsertPhoto?(asset) }
            photos.setRows([strip], count: assets.count == 48 ? "48+" : "\(assets.count)")
            strip.widthAnchor.constraint(equalToConstant: width - 32).isActive = true
            let namer = PlaceNamer()
            placeNamer = namer
            namer.places(from: assets) { [weak self] found in
                guard let self, gen == self.generation else { return }
                self.places.setRows(found.map { spot in
                    MemoryRow(symbol: "mappin.and.ellipse", title: spot.place.name,
                              time: spot.time.formatted(date: .omitted, time: .shortened)) { [weak self] in
                        self?.onInsertPlace?(spot.place)
                    }
                })
                self.relayout()
            }
        }
    }

    private func loadCalendar(_ interval: DateInterval) {
        switch CalendarSource.access {
        case .ask:
            calendar.setRows([MemoryRow(symbol: "calendar", title: "Show events from this day",
                                        detail: "Every calendar synced to this Mac") { [weak self] in
                self?.ask(CalendarSource.requestAccess)
            }])
        case .denied:
            calendar.setRows([MemoryRow(symbol: "lock", title: "Calendar access is off",
                                        detail: "Turn it on in System Settings › Privacy & Security › Calendars") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
            }])
        case .allowed:
            calendar.setRows(CalendarSource.events(in: interval).map { event in
                let title = event.title ?? "Event"
                let time = event.isAllDay ? "All day" : event.startDate.formatted(date: .omitted, time: .shortened)
                let line = event.isAllDay ? "📅 \(title)" : "📅 \(title), \(time)"
                return MemoryRow(symbol: nil, title: title, time: time, detail: event.location) { [weak self] in
                    self?.onInsertText?(line)
                }
            })
        }
    }

    /// Only today, and only what's playing now: Unspool doesn't keep a listening history.
    /// (A song from earlier can still be added by pasting its link.)
    private func loadMusic(_ interval: DateInterval, _ gen: Int) {
        guard interval.contains(Date()) else { music.setRows([]); return }
        NowPlaying.resolve { [weak self] result in
            guard let self, gen == self.generation else { return }
            switch result {
            case .song(let song):
                self.music.setRows([MemoryRow(symbol: "play.circle", title: [song.title, song.artist].filter { !$0.isEmpty }.joined(separator: " — "),
                                              detail: "Playing now") { [weak self] in self?.onInsertSong?(song) }])
            case .web(let web):
                self.music.setRows([MemoryRow(symbol: "play.circle", title: web.title,
                                              detail: [web.subtitle, "Playing now"].filter { !$0.isEmpty }.joined(separator: " · ")) { [weak self] in
                    self?.onInsertWeb?(web)
                }])
            case .text(let line):
                let shown = line.hasPrefix("▶️ ") || line.hasPrefix("🎵 ") ? String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces) : line
                self.music.setRows([MemoryRow(symbol: "play.circle", title: shown, detail: "Playing now") { [weak self] in
                    self?.onInsertText?(line)
                }])
            case .nothing:
                self.music.setRows([])
            }
            self.relayout()
        }
    }

    private func relayout() {
        let sections = [photos, places, calendar, music]
        empty.stringValue = "Nothing from this day yet."
        empty.isHidden = sections.contains { !$0.isHidden }
        content.layoutSubtreeIfNeeded()
        // Measured, not guessed: a guess left a band of empty space above the hint.
        let listHeight = min(maxListHeight, max(20, content.fittingSize.height))
        let height = Self.topInset + header.fittingSize.height + Self.gapBelowHeader + listHeight
            + Self.gapAboveHint + hint.fittingSize.height + Self.bottomInset
        var f = frame
        f.origin.y += f.height - height
        f.size = NSSize(width: width, height: height)
        setFrame(f, display: true, animate: false)
    }
}

/// Top-down stack for the scroll view.
final class FlippedStack: NSStackView {
    override var isFlipped: Bool { true }
}

/// "PHOTOS  12" plus its rows; hidden when it has nothing to show.
final class MemorySection: NSStackView {
    private let header = NSTextField(labelWithString: "")
    private let body = NSStackView()
    private let title: String

    init(_ title: String) {
        self.title = title
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 4
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 2
        addArrangedSubview(header)
        addArrangedSubview(body)
        setRows([])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setRows(_ rows: [NSView], count: String? = nil) {
        body.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for row in rows {
            body.addArrangedSubview(row)
            if !(row is PhotoStrip) { row.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true }
        }
        body.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        let text = title.uppercased() + (count.map { "  \($0)" } ?? (rows.count > 1 ? "  \(rows.count)" : ""))
        header.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor, .kern: 0.6,
        ])
        isHidden = rows.isEmpty
    }
}

/// One clickable line: [icon or time]  title  ·  detail. Highlights on hover.
final class MemoryRow: NSView {
    private let action: () -> Void
    private var hovering = false { didSet { needsDisplay = true } }

    init(symbol: String?, title: String, time: String? = nil, detail: String? = nil, action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        var views: [NSView] = []
        if let time {
            let t = NSTextField(labelWithString: time)
            t.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            t.textColor = .tertiaryLabelColor
            t.widthAnchor.constraint(equalToConstant: 64).isActive = true
            views.append(t)
        } else if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let iv = NSImageView(image: image)
            iv.contentTintColor = .secondaryLabelColor
            iv.widthAnchor.constraint(equalToConstant: 18).isActive = true
            views.append(iv)
        }
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let texts = NSStackView(views: [label])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        if let detail, !detail.isEmpty {
            let d = NSTextField(labelWithString: detail)
            d.font = NSFont.systemFont(ofSize: 11)
            d.textColor = .secondaryLabelColor
            d.lineBreakMode = .byTruncatingTail
            d.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            texts.addArrangedSubview(d)
        }
        views.append(texts)
        let row = NSStackView(views: views)
        row.spacing = 10
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

/// A row of square thumbnails that scrolls sideways.
final class PhotoStrip: NSScrollView {
    private static let side: CGFloat = 92

    init(assets: [PHAsset], onPick: @escaping (PHAsset) -> Void) {
        super.init(frame: .zero)
        drawsBackground = false
        hasHorizontalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        let stack = NSStackView()
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        for asset in assets {
            let thumb = PhotoThumb(side: Self.side) { onPick(asset) }
            if asset.mediaType == .video { thumb.markVideo(seconds: asset.duration) }
            stack.addArrangedSubview(thumb)
            PhotoSource.thumbnail(asset, side: Self.side) { [weak thumb] image in thumb?.image = image }
        }
        documentView = stack
        heightAnchor.constraint(equalToConstant: Self.side).isActive = true
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stack.heightAnchor.constraint(equalToConstant: Self.side),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    // Vertical wheel scrolls the strip sideways too.
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX), let cg = event.cgEvent?.copy() {
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: Double(event.scrollingDeltaY))
            cg.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: 0)
            if let converted = NSEvent(cgEvent: cg) { super.scrollWheel(with: converted); return }
        }
        super.scrollWheel(with: event)
    }
}

final class PhotoThumb: NSView {
    var image: NSImage? { didSet { layer?.contents = image?.layerContents(forContentsScale: 2) } }
    private let action: () -> Void

    init(side: CGFloat, action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.contentsGravity = .resizeAspectFill
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        widthAnchor.constraint(equalToConstant: side).isActive = true
        heightAnchor.constraint(equalToConstant: side).isActive = true
        toolTip = "Add this photo"
    }

    /// A video: its length in the corner, like Photos.
    func markVideo(seconds: TimeInterval) {
        toolTip = "Add this video"
        let s = Int(seconds.rounded())
        let label = NSTextField(labelWithString: String(format: "%d:%02d", s / 60, s % 60))
        label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        label.textColor = .white
        label.wantsLayer = true
        label.shadow = { let sh = NSShadow(); sh.shadowBlurRadius = 3; sh.shadowColor = .black; return sh }()
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { layer?.borderWidth = 2 }
    override func mouseExited(with event: NSEvent) { layer?.borderWidth = 0 }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

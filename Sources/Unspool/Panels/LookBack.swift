import AppKit
import ImageIO
import MapKit
import QuickLookThumbnailing
import UnspoolCore

/// Journal's ways of looking back, each in its own window: a month calendar of entries, a map of
/// where they were written (places, and photos that know where they were taken) and every attachment
/// in a grid. A click opens the note.
@MainActor
final class LookBackWindows {
    static let shared = LookBackWindows()
    private var calendar: NSWindowController?
    private var map: NSWindowController?
    private var files: NSWindowController?

    private func window(_ title: String, size: NSSize, content: NSViewController) -> NSWindowController {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = title
        w.contentViewController = content
        w.setContentSize(size)
        w.isReleasedWhenClosed = false
        w.center()
        return NSWindowController(window: w)
    }

    func showCalendar(host: MainWindowController) {
        if calendar == nil { calendar = window("Calendar", size: NSSize(width: 640, height: 560), content: CalendarViewController(host: host)) }
        (calendar?.contentViewController as? CalendarViewController)?.reload()
        calendar?.showWindow(nil)
    }

    func showMap(host: MainWindowController) {
        if map == nil { map = window("Map", size: NSSize(width: 820, height: 600), content: JournalMapViewController(host: host)) }
        (map?.contentViewController as? JournalMapViewController)?.reload()
        map?.showWindow(nil)
    }

    func showAttachments(host: MainWindowController) {
        if files == nil { files = window("Attachments", size: NSSize(width: 760, height: 560), content: AttachmentsViewController(host: host)) }
        (files?.contentViewController as? AttachmentsViewController)?.reload()
        files?.showWindow(nil)
    }

    static let pictureExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tif", "tiff", "bmp"]

    /// A small picture of an image file, decoded at `pixels` on its long side.
    static func thumbnail(_ url: URL, pixels: CGFloat) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: Int(pixels),
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

// MARK: Calendar

final class CalendarViewController: NSViewController {
    private weak var host: MainWindowController?
    private var month = Calendar.current.dateInterval(of: .month, for: Date())!.start
    private let monthLabel = NSTextField(labelWithString: "")
    private let grid = CalendarGrid()

    init(host: MainWindowController) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let v = NSView()
        monthLabel.font = .systemFont(ofSize: 20, weight: .bold)
        func button(_ symbol: String, _ action: Selector) -> NSButton {
            let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(), target: self, action: action)
            b.bezelStyle = .texturedRounded
            return b
        }
        let today = NSButton(title: "Today", target: self, action: #selector(goToday))
        today.bezelStyle = .texturedRounded
        let bar = NSStackView(views: [monthLabel, NSView(), button("chevron.left", #selector(goBack)), today, button("chevron.right", #selector(goOn))])
        bar.translatesAutoresizingMaskIntoConstraints = false
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.onPick = { [weak self] day, rect in self?.picked(day, rect) }
        v.addSubview(bar)
        v.addSubview(grid)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: v.topAnchor, constant: 16),
            bar.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            bar.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            grid.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 14),
            grid.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16),
            grid.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16),
            grid.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -16),
        ])
        view = v
    }

    func reload() {
        guard let host else { return }
        _ = view
        monthLabel.stringValue = month.formatted(.dateTime.month(.wide).year())
        let vault = host.model.vault
        var days: [String: [EntryMeta]] = [:]
        for e in vault.entries where e.kind == .journal { days[ActivityLog.dayKey(e.created), default: []].append(e) }
        grid.month = month
        grid.entries = days
        grid.picture = { day in
            for e in (days[ActivityLog.dayKey(day)] ?? []).sorted(by: { $0.created < $1.created }) {
                if let name = e.embeds.sorted().first(where: { LookBackWindows.pictureExtensions.contains(($0 as NSString).pathExtension.lowercased()) }) {
                    return vault.attachmentURL(named: name)
                }
            }
            return nil
        }
        grid.reset()
    }

    @objc private func goBack() { month = Calendar.current.date(byAdding: .month, value: -1, to: month)!; reload() }
    @objc private func goOn() { month = Calendar.current.date(byAdding: .month, value: 1, to: month)!; reload() }
    @objc private func goToday() { month = Calendar.current.dateInterval(of: .month, for: Date())!.start; reload() }

    private func picked(_ day: Date, _ rect: NSRect) {
        let list = (grid.entries[ActivityLog.dayKey(day)] ?? []).sorted { $0.created < $1.created }
        guard let host else { return }
        if list.count == 1 { host.editor.open(list[0]); host.window?.makeKeyAndOrderFront(nil); return }
        guard !list.isEmpty else { return }
        let menu = NSMenu()
        for e in list {
            let item = NSMenuItem(title: e.name, action: #selector(openPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = e.url
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.maxY), in: grid)
    }

    @objc private func openPicked(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL, let host, let meta = host.model.vault.entry(at: url) else { return }
        host.editor.open(meta)
        host.window?.makeKeyAndOrderFront(nil)
    }
}

/// The month: weekday letters on top, then a square per day. Days with entries show the day's first
/// photo (or a dot per note); today is ringed.
final class CalendarGrid: NSView {
    var month = Date()
    var entries: [String: [EntryMeta]] = [:]
    var picture: ((Date) -> URL?)?
    var onPick: ((Date, NSRect) -> Void)?
    private var thumbs: [String: NSImage] = [:]
    private var misses: Set<String> = []

    override var isFlipped: Bool { true }

    func reset() {
        thumbs = [:]
        misses = []
        needsDisplay = true
    }

    private var cal: Calendar { Calendar.current }

    private func metrics() -> (head: CGFloat, cell: NSSize, first: Int, days: Int) {
        let days = cal.range(of: .day, in: .month, for: month)!.count
        let weekday = cal.component(.weekday, from: month)
        let first = (weekday - cal.firstWeekday + 7) % 7
        let rows = Int(ceil(Double(first + days) / 7))
        let head: CGFloat = 22
        return (head, NSSize(width: bounds.width / 7, height: (bounds.height - head) / CGFloat(rows)), first, days)
    }

    private func rect(forDay d: Int) -> NSRect {
        let l = metrics()
        let i = l.first + d - 1
        return NSRect(x: CGFloat(i % 7) * l.cell.width, y: l.head + CGFloat(i / 7) * l.cell.height, width: l.cell.width, height: l.cell.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let l = metrics()
        let symbols = cal.veryShortStandaloneWeekdaySymbols
        for i in 0..<7 {
            let s = NSAttributedString(string: symbols[(i + cal.firstWeekday - 1) % 7], attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor,
            ])
            let size = s.size()
            s.draw(at: NSPoint(x: CGFloat(i) * l.cell.width + (l.cell.width - size.width) / 2, y: 2))
        }
        let scale = window?.backingScaleFactor ?? 2
        for d in 1...l.days {
            let day = cal.date(byAdding: .day, value: d - 1, to: month)!
            let key = ActivityLog.dayKey(day)
            let box = rect(forDay: d).insetBy(dx: 3, dy: 3)
            let path = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
            let notes = entries[key] ?? []
            var hasPicture = false
            if !notes.isEmpty {
                if thumbs[key] == nil, !misses.contains(key) {
                    if let url = picture?(day), let image = LookBackWindows.thumbnail(url, pixels: max(box.width, box.height) * scale) {
                        thumbs[key] = image
                    } else {
                        misses.insert(key)
                    }
                }
                if let image = thumbs[key] {
                    hasPicture = true
                    NSGraphicsContext.saveGraphicsState()
                    path.addClip()
                    let fill = max(box.width / image.size.width, box.height / image.size.height)
                    let w = image.size.width * fill, h = image.size.height * fill
                    image.draw(in: NSRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h), from: .zero,
                               operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    NSColor.black.withAlphaComponent(0.25).setFill()
                    box.fill(using: .sourceOver)
                    NSGraphicsContext.restoreGraphicsState()
                } else {
                    Theme.card.setFill()
                    path.fill()
                }
            }
            let isToday = cal.isDateInToday(day)
            let number = NSAttributedString(string: "\(d)", attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: notes.isEmpty ? .regular : .semibold),
                .foregroundColor: hasPicture ? NSColor.white : notes.isEmpty ? NSColor.tertiaryLabelColor : NSColor.labelColor,
            ])
            number.draw(at: NSPoint(x: box.minX + 8, y: box.minY + 6))
            if !notes.isEmpty, !hasPicture {
                // A dot per note, up to three.
                for k in 0..<min(3, notes.count) {
                    let x: CGFloat = box.minX + 9 + CGFloat(k) * 9
                    let dot = NSRect(x: x, y: box.maxY - 13, width: 5, height: 5)
                    Theme.tag.setFill()
                    NSBezierPath(ovalIn: dot).fill()
                }
            }
            if isToday {
                NSColor.controlAccentColor.setStroke()
                path.lineWidth = 2
                path.stroke()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let l = metrics()
        for d in 1...l.days where rect(forDay: d).contains(p) {
            onPick?(cal.date(byAdding: .day, value: d - 1, to: month)!, rect(forDay: d))
            return
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { thumbs = [:]; misses = [] }
        super.setFrameSize(newSize)
    }
}

// MARK: Map

/// Pins for the places in notes (📍 cards) and for photos in notes that carry where they were taken.
final class JournalMapViewController: NSViewController, MKMapViewDelegate {
    private weak var host: MainWindowController?
    private let map = MKMapView()
    private let empty = NSTextField(labelWithString: "No places yet. Add one with + › Where I Am, or add photos taken on your phone.")

    final class Pin: MKPointAnnotation {
        var note: URL?
    }

    init(host: MainWindowController) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        map.delegate = self
        empty.textColor = .secondaryLabelColor
        empty.alignment = .center
        empty.translatesAutoresizingMaskIntoConstraints = false
        map.addSubview(empty)
        NSLayoutConstraint.activate([
            empty.centerXAnchor.constraint(equalTo: map.centerXAnchor),
            empty.bottomAnchor.constraint(equalTo: map.bottomAnchor, constant: -24),
        ])
        view = map
    }

    func reload() {
        guard let host else { return }
        _ = view
        map.removeAnnotations(map.annotations)
        let vault = host.model.vault
        var pins: [Pin] = []
        for e in vault.entries where e.kind == .journal {
            let when = e.created.formatted(date: .abbreviated, time: .omitted)
            if e.contents.contains("places"), let text = try? String(contentsOf: e.url, encoding: .utf8) {
                for (_, place) in Place.lines(in: text) {
                    let pin = Pin()
                    pin.coordinate = CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
                    pin.title = place.title
                    pin.subtitle = "\(e.name) · \(when)"
                    pin.note = e.url
                    pins.append(pin)
                }
            }
            for name in e.embeds where LookBackWindows.pictureExtensions.contains((name as NSString).pathExtension.lowercased()) {
                guard let at = Self.location(of: vault.attachmentURL(named: name)) else { continue }
                let pin = Pin()
                pin.coordinate = at
                pin.title = e.name
                pin.subtitle = "Photo · \(when)"
                pin.note = e.url
                pins.append(pin)
            }
        }
        map.addAnnotations(pins)
        empty.isHidden = !pins.isEmpty
        if pins.count == 1 {
            map.setRegion(MKCoordinateRegion(center: pins[0].coordinate, latitudinalMeters: 4000, longitudinalMeters: 4000), animated: false)
        } else if !pins.isEmpty {
            map.showAnnotations(pins, animated: false)
        }
    }

    /// Where a photo was taken, from its GPS metadata (read from the header only).
    static func location(of url: URL) -> CLLocationCoordinate2D? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
              var lat = gps[kCGImagePropertyGPSLatitude] as? Double, var lon = gps[kCGImagePropertyGPSLongitude] as? Double else { return nil }
        if (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" { lat = -lat }
        if (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" { lon = -lon }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard annotation is Pin else { return nil }
        let v = mapView.dequeueReusableAnnotationView(withIdentifier: "pin") as? MKMarkerAnnotationView
            ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "pin")
        v.annotation = annotation
        v.canShowCallout = true
        v.markerTintColor = (annotation.subtitle ?? "")?.hasPrefix("Photo") == true ? .systemOrange : .systemRed
        v.glyphImage = NSImage(systemSymbolName: (annotation.subtitle ?? "")?.hasPrefix("Photo") == true ? "photo" : "book.closed", accessibilityDescription: nil)
        let open = NSButton(title: "Open", target: nil, action: nil)
        open.bezelStyle = .rounded
        v.rightCalloutAccessoryView = open
        return v
    }

    func mapView(_ mapView: MKMapView, annotationView view: MKAnnotationView, calloutAccessoryControlTapped control: NSControl) {
        guard let pin = view.annotation as? Pin, let url = pin.note, let host, let meta = host.model.vault.entry(at: url) else { return }
        host.editor.open(meta)
        host.window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: Attachments

/// Every file attached to a note, newest note first, as thumbnails. A double-click opens its note.
final class AttachmentsViewController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private weak var host: MainWindowController?
    private let collection = NSCollectionView()
    private let kinds = NSSegmentedControl(labels: ["All", "Photos", "Videos", "Audio", "PDFs", "Other"], trackingMode: .selectOne, target: nil, action: nil)
    private var items: [(name: String, note: EntryMeta)] = []
    private var thumbs: [String: NSImage] = [:]

    init(host: MainWindowController) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let v = NSView()
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 132, height: 150)
        layout.minimumInteritemSpacing = 10
        layout.minimumLineSpacing = 12
        layout.sectionInset = NSEdgeInsets(top: 12, left: 16, bottom: 16, right: 16)
        collection.collectionViewLayout = layout
        collection.dataSource = self
        collection.delegate = self
        collection.isSelectable = true
        collection.backgroundColors = [.clear]
        collection.register(AttachmentItem.self, forItemWithIdentifier: AttachmentItem.id)
        let scroll = NSScrollView()
        scroll.documentView = collection
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        kinds.selectedSegment = 0
        kinds.target = self
        kinds.action = #selector(kindChanged)
        kinds.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(kinds)
        v.addSubview(scroll)
        NSLayoutConstraint.activate([
            kinds.topAnchor.constraint(equalTo: v.topAnchor, constant: 14),
            kinds.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            scroll.topAnchor.constraint(equalTo: kinds.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        let click = NSClickGestureRecognizer(target: self, action: #selector(doubleClicked(_:)))
        click.numberOfClicksRequired = 2
        collection.addGestureRecognizer(click)
        view = v
    }

    @objc private func kindChanged() { reload() }

    private func kind(_ name: String) -> Int {
        let ext = (name as NSString).pathExtension.lowercased()
        if LookBackWindows.pictureExtensions.contains(ext) { return 1 }
        if VideoAttachmentCell.extensions.contains(ext) { return 2 }
        if AudioAttachmentCell.extensions.contains(ext) { return 3 }
        if ext == "pdf" { return 4 }
        return 5
    }

    func reload() {
        guard let host else { return }
        _ = view
        var seen = Set<String>()
        items = []
        for e in host.model.vault.entries.sorted(by: { $0.created > $1.created }) {
            for name in e.embeds.sorted() where !seen.contains(name) && !name.lowercased().hasSuffix(".drawing") {
                if kinds.selectedSegment > 0, kind(name) != kinds.selectedSegment { continue }
                seen.insert(name)
                items.append((name, e))
            }
        }
        collection.reloadData()
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: AttachmentItem.id, for: indexPath) as! AttachmentItem
        let entry = items[indexPath.item]
        item.configure(name: entry.name, note: entry.note.name, image: thumbs[entry.name])
        if thumbs[entry.name] == nil, let url = host?.model.vault.attachmentURL(named: entry.name) {
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 120, height: 100),
                                                       scale: view.window?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
            let name = entry.name
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
                guard let cg = rep?.cgImage else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.thumbs[name] = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
                        if let i = self.items.firstIndex(where: { $0.name == name }) {
                            self.collection.reloadItems(at: [IndexPath(item: i, section: 0)])
                        }
                    }
                }
            }
        }
        return item
    }

    @objc private func doubleClicked(_ g: NSClickGestureRecognizer) {
        let p = g.location(in: collection)
        guard let path = collection.indexPathForItem(at: p), let host else { return }
        host.editor.open(items[path.item].note)
        host.window?.makeKeyAndOrderFront(nil)
    }
}

final class AttachmentItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("attachment")
    private let picture = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let note = NSTextField(labelWithString: "")

    override func loadView() {
        let v = NSView()
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.wantsLayer = true
        picture.layer?.cornerRadius = 8
        picture.layer?.masksToBounds = true
        name.font = .systemFont(ofSize: 11, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        note.font = .systemFont(ofSize: 10)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        for x in [picture, name, note] as [NSView] {
            x.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(x)
        }
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: v.topAnchor),
            picture.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            picture.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            picture.heightAnchor.constraint(equalToConstant: 110),
            name.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 6),
            name.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            name.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            note.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 1),
            note.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            note.trailingAnchor.constraint(equalTo: v.trailingAnchor),
        ])
        view = v
    }

    func configure(name: String, note: String, image: NSImage?) {
        self.name.stringValue = name
        self.note.stringValue = note
        picture.image = image ?? NSWorkspace.shared.icon(for: .data)
        view.toolTip = "\(name)\nin “\(note)” · double-click to open"
    }
}

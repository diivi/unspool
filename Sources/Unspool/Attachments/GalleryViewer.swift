import AppKit
import ImageIO

/// A gallery opened from its collage: one picture at a time over the whole window, darkened behind.
/// ← → (or a two-finger swipe, or the arrows) slide through; Esc, ✕ or a click beside the picture
/// closes it. Only the picture shown and its neighbours are decoded, at screen size.
@MainActor
final class GalleryViewer: NSWindow {
    private static var current: GalleryViewer?

    static func show(_ urls: [URL], at index: Int, over parent: NSWindow) {
        current?.close()
        let viewer = GalleryViewer(urls: urls, index: index, parent: parent)
        current = viewer
        parent.addChildWindow(viewer, ordered: .above)
        viewer.alphaValue = 0
        viewer.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.18; viewer.animator().alphaValue = 1 }
    }

    private let stage: ViewerView
    private weak var host: NSWindow?

    private init(urls: [URL], index: Int, parent: NSWindow) {
        stage = ViewerView(urls: urls, index: index)
        host = parent
        super.init(contentRect: parent.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        contentView = stage
        stage.onClose = { [weak self] in self?.dismiss() }
        NotificationCenter.default.addObserver(self, selector: #selector(follow), name: NSWindow.didResizeNotification, object: parent)
        NotificationCenter.default.addObserver(self, selector: #selector(follow), name: NSWindow.didMoveNotification, object: parent)
    }

    override var canBecomeKey: Bool { true }

    @objc private func follow() {
        if let host { setFrame(host.frame, display: true) }
    }

    func dismiss() {
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; animator().alphaValue = 0 }, completionHandler: {
            MainActor.assumeIsolated {
                self.host?.removeChildWindow(self)
                self.orderOut(nil)
                self.host?.makeKey()
                if Self.current === self { Self.current = nil }
            }
        })
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }
}

private final class ViewerView: NSView {
    let urls: [URL]
    private(set) var index: Int
    var onClose: (() -> Void)?
    private var cache: [Int: NSImage] = [:]
    private var swipe: CGFloat = 0
    private let counter = NSTextField(labelWithString: "")
    private lazy var previous = button("chevron.left", #selector(goBack))
    private lazy var next = button("chevron.right", #selector(goOn))
    private lazy var close = button("xmark", #selector(closeIt))

    init(urls: [URL], index: Int) {
        self.urls = urls
        self.index = index
        super.init(frame: .zero)
        counter.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        counter.textColor = NSColor.white.withAlphaComponent(0.7)
        counter.alignment = .center
        addSubview(counter)
        update()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }

    private func button(_ symbol: String, _ action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .semibold).applying(.init(paletteColors: [.white])))
        let b = NSButton(image: image ?? NSImage(), target: self, action: action)
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        b.layer?.cornerRadius = 18
        addSubview(b)
        return b
    }

    override func layout() {
        super.layout()
        let d: CGFloat = 36
        previous.frame = NSRect(x: 20, y: bounds.midY - d / 2, width: d, height: d)
        next.frame = NSRect(x: bounds.maxX - 20 - d, y: bounds.midY - d / 2, width: d, height: d)
        close.frame = NSRect(x: bounds.maxX - 20 - d, y: 20, width: d, height: d)
        counter.frame = NSRect(x: bounds.midX - 60, y: bounds.maxY - 34, width: 120, height: 18)
    }

    /// Where the picture sits: as big as fits, clear of the arrows.
    private func pictureRect(_ image: NSImage) -> NSRect {
        let area = bounds.insetBy(dx: 76, dy: 52)
        let s = min(area.width / image.size.width, area.height / image.size.height, 1)
        let w = image.size.width * s, h = image.size.height * s
        return NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.92).setFill()
        bounds.fill()
        guard let image = image(index) else { return }
        let r = pictureRect(image)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).addClip()
        image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The picture at screen size (points), decoded once and kept while it's this one or a neighbour.
    private func image(_ i: Int) -> NSImage? {
        guard urls.indices.contains(i) else { return nil }
        if let hit = cache[i] { return hit }
        let screen = window?.screen ?? NSScreen.main
        let px = max(screen?.frame.width ?? 1600, screen?.frame.height ?? 1000) * (screen?.backingScaleFactor ?? 2)
        guard let src = CGImageSourceCreateWithURL(urls[i] as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: Int(px),
              ] as CFDictionary) else { return nil }
        let scale = screen?.backingScaleFactor ?? 2
        let image = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
        cache[i] = image
        return image
    }

    private func update() {
        cache = cache.filter { abs($0.key - index) <= 1 }
        counter.stringValue = "\(index + 1) of \(urls.count)"
        previous.isHidden = index == 0
        next.isHidden = index == urls.count - 1
        needsDisplay = true
    }

    @objc private func goBack() { if index > 0 { index -= 1; update() } }
    @objc private func goOn() { if index < urls.count - 1 { index += 1; update() } }
    @objc private func closeIt() { onClose?() }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: goBack()
        case 124, 49: goOn()
        case 53: closeIt()
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { closeIt() }

    /// A click beside the picture closes the viewer; on it, nothing.
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let image = image(index), pictureRect(image).contains(p) { return }
        closeIt()
    }

    /// Two-finger swipe left or right slides to the next or previous picture, once per swipe.
    private var swiped = false
    override func scrollWheel(with event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { return }
        if event.phase == .began { swipe = 0; swiped = false }
        if event.phase == .ended || event.phase == .cancelled || event.momentumPhase != [] {
            if event.phase == .ended || event.phase == .cancelled { swipe = 0 }
            return
        }
        guard !swiped, abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY) else { return }
        swipe += event.scrollingDeltaX
        if abs(swipe) > 50 {
            swiped = true
            swipe < 0 ? goOn() : goBack()
        }
    }
}

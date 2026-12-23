import AppKit
import AVFoundation
import ImageIO
import PDFKit
import UnspoolCore

// MARK: Gallery

/// Two or more pictures on one line (`![[a.jpg]] ![[b.jpg]]`), shown as one collage like Apple
/// Journal's. On disk it stays a line of ordinary embeds, so other apps show the pictures side by side.
final class GalleryAttachment: NSTextAttachment {
    let names: [String]
    let urls: [URL]

    @MainActor
    init(names: [String], vault: Vault) {
        self.names = names
        urls = names.map { vault.attachmentURL(named: $0) }
        super.init(data: nil, ofType: nil)
        attachmentCell = GalleryCell(urls: urls, attachment: self)
    }

    required init?(coder: NSCoder) { fatalError() }

    var markdown: String { names.map { "![[\($0)]]" }.joined(separator: " ") }
}

/// The collage: two side by side; three as one big and two stacked; four in a grid; five or more as
/// two over three, the last tile saying "+N" for the rest. Each tile decodes only the pixels it shows.
final class GalleryCell: NSTextAttachmentCell {
    let urls: [URL]
    private var sizes: [CGSize?]
    private var decoded: [Int: (image: NSImage, pixels: CGFloat)] = [:]
    private(set) var lastFrame = NSRect.zero
    static let padding: CGFloat = 10
    static let shown = 5
    private static let gap: CGFloat = 3

    init(urls: [URL], attachment: GalleryAttachment) {
        self.urls = urls
        sizes = urls.map(Self.pixelSize)
        super.init(imageCell: nil)
        self.attachment = attachment
    }

    required init(coder: NSCoder) { fatalError() }

    /// A picture's size (upright), read from its header without decoding it.
    static func pixelSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? CGFloat, let h = p[kCGImagePropertyPixelHeight] as? CGFloat, w > 0, h > 0 else { return nil }
        return (5...8).contains(p[kCGImagePropertyOrientation] as? Int ?? 1) ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    private var ratio: CGFloat {
        switch urls.count {
        case 2: 0.6
        case 3: 0.66
        case 4: 0.75
        default: 0.8
        }
    }

    private func width(for lineWidth: CGFloat) -> CGFloat {
        let (layout, cards) = MainActor.assumeIsolated { (Settings.cardLayout, Settings.cardWidth) }
        return floor(layout == "full" ? lineWidth : min(max(cards, 320), lineWidth))
    }

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
                            glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let w = width(for: max(120, lineFrag.width - 2))
        lastHeight = floor(w * ratio) + Self.padding * 2
        return NSRect(x: 0, y: cellBaselineOffset().y, width: w, height: lastHeight)
    }

    override func cellSize() -> NSSize {
        let w = width(for: 650)
        return NSSize(width: w, height: floor(w * ratio) + Self.padding * 2)
    }

    private var lastHeight: CGFloat = 0
    override func cellBaselineOffset() -> NSPoint {
        let h = lastHeight
        return MainActor.assumeIsolated { Settings.inlineBaselineOffset(height: h, fontSize: Settings.fontSize) }
    }

    /// The tiles of a collage of `count` pictures filling `r` (y down).
    static func tiles(count n: Int, in r: NSRect) -> [NSRect] {
        let g = gap
        func row(_ y: CGFloat, _ h: CGFloat, _ k: Int) -> [NSRect] {
            let w = (r.width - g * CGFloat(k - 1)) / CGFloat(k)
            return (0..<k).map { NSRect(x: r.minX + CGFloat($0) * (w + g), y: y, width: w, height: h) }
        }
        switch n {
        case ...1: return [r]
        case 2: return row(r.minY, r.height, 2)
        case 3:
            let big = floor((r.width - g) * 0.62), small = r.width - g - big, h = (r.height - g) / 2
            return [NSRect(x: r.minX, y: r.minY, width: big, height: r.height),
                    NSRect(x: r.minX + big + g, y: r.minY, width: small, height: h),
                    NSRect(x: r.minX + big + g, y: r.minY + h + g, width: small, height: h)]
        case 4:
            let h = (r.height - g) / 2
            return row(r.minY, h, 2) + row(r.minY + h + g, h, 2)
        default:
            let top = floor((r.height - g) * 0.56)
            return row(r.minY, top, 2) + row(r.minY + top + g, r.height - top - g, 3)
        }
    }

    /// The picture under `point` (in the text view), if any.
    func picture(at point: NSPoint) -> Int? {
        let rects = Self.tiles(count: min(urls.count, Self.shown), in: lastFrame.insetBy(dx: 0, dy: Self.padding))
        guard let i = rects.firstIndex(where: { $0.insetBy(dx: -2, dy: -2).contains(point) }) else { return nil }
        return i
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        lastFrame = cellFrame
        let area = cellFrame.insetBy(dx: 0, dy: Self.padding)
        let scale = controlView?.window?.backingScaleFactor ?? 2
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: area, xRadius: 8, yRadius: 8).addClip()
        let rects = Self.tiles(count: min(urls.count, Self.shown), in: area)
        for (i, tile) in rects.enumerated() {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: tile).addClip()
            if let size = sizes[i] {
                // Fill the tile, cropping the overflow (aspect fill).
                let fill = max(tile.width / size.width, tile.height / size.height)
                let drawn = NSSize(width: size.width * fill, height: size.height * fill)
                let needed = max(drawn.width, drawn.height) * scale
                if decoded[i] == nil || decoded[i]!.pixels < needed * 0.9 { decode(i, maxPixels: needed) }
                let rect = NSRect(x: tile.midX - drawn.width / 2, y: tile.midY - drawn.height / 2, width: drawn.width, height: drawn.height)
                if let image = decoded[i]?.image {
                    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
            } else {
                Theme.card.setFill()
                tile.fill()
                NSImage(systemSymbolName: "photo", accessibilityDescription: nil)?
                    .draw(in: NSRect(x: tile.midX - 10, y: tile.midY - 8, width: 20, height: 16), from: .zero,
                          operation: .sourceOver, fraction: 0.4, respectFlipped: true, hints: nil)
            }
            if i == rects.count - 1, urls.count > Self.shown {
                NSColor.black.withAlphaComponent(0.45).setFill()
                tile.fill(using: .sourceOver)
                let more = NSAttributedString(string: "+\(urls.count - Self.shown + 1)", attributes: [
                    .font: NSFont.systemFont(ofSize: min(28, tile.height * 0.3), weight: .semibold), .foregroundColor: NSColor.white,
                ])
                let s = more.size()
                more.draw(at: NSPoint(x: tile.midX - s.width / 2, y: tile.midY - s.height / 2))
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func decode(_ i: Int, maxPixels: CGFloat) {
        guard let src = CGImageSourceCreateWithURL(urls[i] as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(ceil(maxPixels)),
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return }
        decoded[i] = (NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), CGFloat(max(cg.width, cg.height)))
    }
}

// MARK: Video

/// A video in the note: its first frame with a play button and its length. Clicking plays it right
/// there (the editor puts a player over the card); until then nothing but the still is in memory.
final class VideoAttachmentCell: NSTextAttachmentCell {
    static let extensions: Set<String> = ["mov", "mp4", "m4v", "3gp"]
    let url: URL
    private var poster: NSImage?
    private var aspect: CGFloat = 16 / 9
    private var length: String?
    private var started = false
    private weak var view: NSView?
    private(set) var lastFrame = NSRect.zero
    static let padding: CGFloat = 10
    private static let maxHeight: CGFloat = 520

    init(url: URL, attachment: UnspoolAttachment) {
        self.url = url
        super.init(imageCell: nil)
        self.attachment = attachment
    }

    required init(coder: NSCoder) { fatalError() }

    private func displaySize(maxWidth: CGFloat) -> NSSize {
        let (layout, cards) = MainActor.assumeIsolated { (Settings.cardLayout, Settings.cardWidth) }
        let requested = layout == "full" ? maxWidth : (attachment as? UnspoolAttachment)?.width ?? max(cards, 320)
        var w = min(requested, maxWidth)
        var h = w / aspect
        if h > Self.maxHeight { h = Self.maxHeight; w = h * aspect }
        return NSSize(width: floor(w), height: floor(h))
    }

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
                            glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let size = displaySize(maxWidth: max(120, lineFrag.width - 2))
        lastHeight = size.height + Self.padding * 2
        return NSRect(x: 0, y: cellBaselineOffset().y, width: size.width, height: lastHeight)
    }

    override func cellSize() -> NSSize {
        let s = displaySize(maxWidth: 650)
        return NSSize(width: s.width, height: s.height + Self.padding * 2)
    }

    private var lastHeight: CGFloat = 0
    override func cellBaselineOffset() -> NSPoint {
        let h = lastHeight
        return MainActor.assumeIsolated { Settings.inlineBaselineOffset(height: h, fontSize: Settings.fontSize) }
    }

    /// Where the picture is drawn (in the text view), for the player that takes its place.
    var videoRect: NSRect { lastFrame.insetBy(dx: 0, dy: Self.padding) }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        lastFrame = cellFrame
        view = controlView
        if !started { load() }
        let rect = cellFrame.insetBy(dx: 0, dy: Self.padding)
        let clip = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        NSGraphicsContext.saveGraphicsState()
        clip.addClip()
        NSColor.black.setFill()
        rect.fill()
        poster?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()

        // The play button: a dark glassy disc with a white triangle.
        let d = min(54, rect.height * 0.4)
        let disc = NSRect(x: rect.midX - d / 2, y: rect.midY - d / 2, width: d, height: d)
        NSColor.black.withAlphaComponent(0.45).setFill()
        NSBezierPath(ovalIn: disc).fill()
        NSColor.white.withAlphaComponent(0.85).setStroke()
        let ring = NSBezierPath(ovalIn: disc.insetBy(dx: 1, dy: 1))
        ring.lineWidth = 1.5
        ring.stroke()
        let t = d * 0.34
        let tri = NSBezierPath()
        tri.move(to: NSPoint(x: disc.midX - t * 0.38, y: disc.midY - t / 2))
        tri.line(to: NSPoint(x: disc.midX + t * 0.62, y: disc.midY))
        tri.line(to: NSPoint(x: disc.midX - t * 0.38, y: disc.midY + t / 2))
        tri.close()
        NSColor.white.setFill()
        tri.fill()

        if let length {
            let label = NSAttributedString(string: length, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white,
            ])
            let s = label.size()
            let badge = NSRect(x: rect.minX + 8, y: rect.maxY - s.height - 12, width: s.width + 12, height: s.height + 4)
            NSColor.black.withAlphaComponent(0.5).setFill()
            NSBezierPath(roundedRect: badge, xRadius: badge.height / 2, yRadius: badge.height / 2).fill()
            label.draw(at: NSPoint(x: badge.minX + 6, y: badge.minY + 2))
        }
    }

    /// Reads the first frame and the length off the main thread, then redraws (and re-lays out the
    /// line if the video isn't 16:9).
    private func load() {
        started = true
        let url = url
        Task.detached(priority: .userInitiated) { [weak self] in
            let asset = AVURLAsset(url: url)
            let seconds = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1400, height: 1400)
            let still = try? await generator.image(at: CMTime(seconds: min(0.2, seconds / 2), preferredTimescale: 600)).image
            await MainActor.run { [weak self] in
                guard let self else { return }
                if seconds.isFinite, seconds > 0 {
                    let s = Int(seconds.rounded())
                    self.length = s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
                }
                if let still {
                    self.poster = NSImage(cgImage: still, size: NSSize(width: still.width, height: still.height))
                    let a = CGFloat(still.width) / CGFloat(max(1, still.height))
                    if abs(a - self.aspect) > 0.01 {
                        self.aspect = a
                        self.relayout()
                    }
                }
                self.view?.needsDisplay = true
            }
        }
    }

    private func relayout() {
        guard let tv = view as? NSTextView, let storage = tv.textStorage, let me = attachment else { return }
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard (value as? NSTextAttachment) === me else { return }
            tv.layoutManager?.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            stop.pointee = true
        }
    }
}

// MARK: PDF

/// A PDF in the note: its first page at card width, with its page count. A click opens Quick Look,
/// where you can page through it. The page is drawn once, at the size shown, and the document let go.
final class PDFAttachmentCell: NSTextAttachmentCell {
    let url: URL
    private let pages: Int
    private let aspect: CGFloat
    private var rendered: (image: NSImage, width: CGFloat)?
    static let padding: CGFloat = 10

    init(url: URL, attachment: UnspoolAttachment) {
        self.url = url
        let doc = PDFDocument(url: url)
        pages = doc?.pageCount ?? 0
        if let box = doc?.page(at: 0)?.bounds(for: .cropBox), box.height > 0 {
            let rotated = (doc?.page(at: 0)?.rotation ?? 0) % 180 != 0
            aspect = rotated ? box.height / box.width : box.width / box.height
        } else {
            aspect = 0.77
        }
        super.init(imageCell: nil)
        self.attachment = attachment
    }

    required init(coder: NSCoder) { fatalError() }

    private func displaySize(maxWidth: CGFloat) -> NSSize {
        let (layout, cards) = MainActor.assumeIsolated { (Settings.cardLayout, Settings.cardWidth) }
        let requested = layout == "full" ? maxWidth : (attachment as? UnspoolAttachment)?.width ?? min(max(cards, 280), 380)
        var w = min(requested, maxWidth)
        var h = w / aspect
        if h > 480 { h = 480; w = h * aspect }
        return NSSize(width: floor(w), height: floor(h))
    }

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
                            glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let size = displaySize(maxWidth: max(120, lineFrag.width - 2))
        lastHeight = size.height + Self.padding * 2
        return NSRect(x: 0, y: cellBaselineOffset().y, width: size.width, height: lastHeight)
    }

    override func cellSize() -> NSSize {
        let s = displaySize(maxWidth: 650)
        return NSSize(width: s.width, height: s.height + Self.padding * 2)
    }

    private var lastHeight: CGFloat = 0
    override func cellBaselineOffset() -> NSPoint {
        let h = lastHeight
        return MainActor.assumeIsolated { Settings.inlineBaselineOffset(height: h, fontSize: Settings.fontSize) }
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let rect = cellFrame.insetBy(dx: 0, dy: Self.padding)
        let scale = controlView?.window?.backingScaleFactor ?? 2
        if rendered == nil || abs(rendered!.width - rect.width) > 1 {
            if let page = PDFDocument(url: url)?.page(at: 0) {
                rendered = (page.thumbnail(of: NSSize(width: rect.width * scale, height: rect.height * scale), for: .cropBox), rect.width)
            }
        }
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        NSColor.white.setFill()
        rect.fill()
        rendered?.image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        Theme.cardBorder.setStroke()
        path.lineWidth = 1
        path.stroke()

        let label = NSAttributedString(string: pages == 1 ? "PDF" : "PDF · \(pages) pages", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white,
        ])
        let s = label.size()
        let badge = NSRect(x: rect.minX + 8, y: rect.maxY - s.height - 12, width: s.width + 14, height: s.height + 4)
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: badge, xRadius: badge.height / 2, yRadius: badge.height / 2).fill()
        label.draw(at: NSPoint(x: badge.minX + 7, y: badge.minY + 2))
    }
}

// MARK: Audio

/// A sound file (a voice recording, a song) as a slim player: play/pause, its name, a bar to scrub
/// and the time. Clicking the button plays or pauses; clicking the bar jumps there.
final class AudioAttachmentCell: NSTextAttachmentCell, AVAudioPlayerDelegate {
    static let extensions: Set<String> = ["m4a", "mp3", "wav", "aac", "caf", "aif", "aiff", "flac"]
    let url: URL
    private let name: String
    private var duration: TimeInterval = 0
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private weak var view: NSView?
    private(set) var lastFrame = NSRect.zero
    static let height: CGFloat = 64

    init(url: URL, name: String, attachment: UnspoolAttachment) {
        self.url = url
        self.name = (name as NSString).deletingPathExtension
        super.init(textCell: "")
        self.attachment = attachment
        duration = (try? AVAudioPlayer(contentsOf: url))?.duration ?? 0
    }

    required init(coder: NSCoder) { fatalError() }

    deinit { timer?.invalidate() }

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
                            glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let (layout, cards) = MainActor.assumeIsolated { (Settings.cardLayout, Settings.cardWidth) }
        let w = layout == "full" ? max(200, lineFrag.width - 2) : min(max(cards, 300), max(200, lineFrag.width - 2))
        return NSRect(x: 0, y: cellBaselineOffset().y, width: w, height: Self.height + 12)
    }

    override func cellSize() -> NSSize { NSSize(width: 420, height: Self.height + 12) }
    override func cellBaselineOffset() -> NSPoint {
        MainActor.assumeIsolated { Settings.inlineBaselineOffset(height: Self.height + 12, fontSize: Settings.fontSize) }
    }

    var isPlaying: Bool { player?.isPlaying ?? false }

    private func layoutRects(_ card: NSRect) -> (button: NSRect, bar: NSRect) {
        let button = NSRect(x: card.minX + 14, y: card.midY - 18, width: 36, height: 36)
        let bar = NSRect(x: button.maxX + 14, y: card.midY + 8, width: card.maxX - button.maxX - 28, height: 4)
        return (button, bar)
    }

    private static func time(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        view = controlView
        lastFrame = cellFrame
        let card = cellFrame.insetBy(dx: 0.5, dy: 6.5)
        let path = NSBezierPath(roundedRect: card, xRadius: 10, yRadius: 10)
        Theme.card.setFill()
        path.fill()
        Theme.cardBorder.setStroke()
        path.lineWidth = 1
        path.stroke()

        let (button, bar) = layoutRects(card)
        Theme.text.setFill()
        NSBezierPath(ovalIn: button).fill()
        let symbol = NSImage(systemSymbolName: isPlaying ? "pause.fill" : "play.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .bold).applying(.init(paletteColors: [Theme.background])))
        if let symbol {
            let s = symbol.size
            symbol.draw(in: NSRect(x: button.midX - s.width / 2 + (isPlaying ? 0 : 1.5), y: button.midY - s.height / 2, width: s.width, height: s.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        let title = NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: Theme.text])
        let current = player?.currentTime ?? 0
        let times = NSAttributedString(string: player == nil ? Self.time(duration) : "\(Self.time(current)) / \(Self.time(duration))", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: Theme.secondary,
        ])
        let ts = times.size()
        times.draw(at: NSPoint(x: bar.maxX - ts.width, y: card.midY - 18))
        title.draw(with: NSRect(x: bar.minX, y: card.midY - 18, width: bar.width - ts.width - 10, height: 18),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

        Theme.divider.setFill()
        NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
        if duration > 0 {
            var done = bar
            done.size.width = bar.width * CGFloat(min(1, current / duration))
            Theme.text.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: done, xRadius: 2, yRadius: 2).fill()
        }
    }

    /// A click on the card at `point` (in the text view).
    func click(at point: NSPoint) {
        let card = lastFrame.insetBy(dx: 0.5, dy: 6.5)
        let (_, bar) = layoutRects(card)
        if duration > 0, bar.insetBy(dx: -2, dy: -10).contains(point) {
            if player == nil { prepare() }
            player?.currentTime = duration * Double(min(1, max(0, (point.x - bar.minX) / bar.width)))
            view?.setNeedsDisplay(lastFrame)
            return
        }
        isPlaying ? pause() : play()
    }

    private func prepare() {
        player = try? AVAudioPlayer(contentsOf: url)
        player?.delegate = self
        player?.prepareToPlay()
        if let d = player?.duration, d > 0 { duration = d }
    }

    func play() {
        if player == nil { prepare() }
        player?.play()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            self.view?.setNeedsDisplay(self.lastFrame)
        }
        view?.setNeedsDisplay(lastFrame)
    }

    func pause() {
        player?.pause()
        timer?.invalidate()
        timer = nil
        view?.setNeedsDisplay(lastFrame)
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        timer?.invalidate()
        timer = nil
        player.currentTime = 0
        view?.setNeedsDisplay(lastFrame)
    }
}

import AppKit
import UnspoolCore
import ImageIO

/// A song in the text: one U+FFFC character drawn as a card; on disk, its markdown line.
final class SongAttachment: NSTextAttachment {
    let song: Song

    @MainActor
    init(song: Song) {
        self.song = song
        super.init(data: nil, ofType: nil)
        attachmentCell = SongCardCell(song: song)
    }

    required init?(coder: NSCoder) { fatalError() }

    var markdown: String { song.markdown }

    /// Opens the song in the Spotify app when it's installed, else on the web.
    /// Apple Music and Podcasts links open their apps by themselves.
    @MainActor
    func open() {
        if let app = song.appURL, NSWorkspace.shared.urlForApplication(toOpen: app) != nil {
            NSWorkspace.shared.open(app)
        } else {
            NSWorkspace.shared.open(song.link)
        }
    }
}

/// A place in the text: `📍 [Name, City](https://maps.apple.com/?ll=…)` on disk, a slim banner on
/// screen. A click opens Maps.
final class PlaceAttachment: NSTextAttachment {
    let place: Place

    @MainActor
    init(place: Place) {
        self.place = place
        super.init(data: nil, ofType: nil)
        attachmentCell = PlaceBannerCell(place: place)
    }

    required init?(coder: NSCoder) { fatalError() }

    var markdown: String { place.markdown }

    @MainActor func open() { NSWorkspace.shared.open(place.link) }
}

/// A card as wide as the text (up to UnspoolCore's `Cards.maxWidth`), drawn by `Cards` exactly as on
/// the iPhone. Sized from the editor's font, so it grows and shrinks with ⌘+ / ⌘−.
class CardCell: NSTextAttachmentCell {
    var pointSize: CGFloat = 16
    weak var view: NSView?
    var lastFrame = NSRect.zero

    var margin: CGFloat { 0 }
    func cardHeight() -> CGFloat { 0 }
    func drawCard(_ ctx: CGContext, in rect: CGRect, dark: Bool) {}

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
                            glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        if let storage = textContainer.layoutManager?.textStorage, charIndex < storage.length,
           let font = storage.attribute(.font, at: charIndex, effectiveRange: nil) as? NSFont {
            pointSize = font.pointSize
        }
        let available = lineFrag.width - 4
        let (layout, chosen) = MainActor.assumeIsolated { (Settings.cardLayout, Settings.cardWidth) }
        let width = layout == "full" ? max(200, available) : min(max(200, available), chosen)
        // TextKit takes the baseline offset from this frame's y, not from cellBaselineOffset().
        return NSRect(x: 0, y: cellBaselineOffset().y, width: width, height: cardHeight() + margin * 2)
    }

    override func cellSize() -> NSSize { NSSize(width: Cards.maxWidth, height: cardHeight() + margin * 2) }
    /// Inline: text beside the card lines up with its middle, not its bottom edge.
    override func cellBaselineOffset() -> NSPoint {
        let height = cardHeight() + margin * 2
        return MainActor.assumeIsolated { Settings.inlineBaselineOffset(height: height, fontSize: pointSize) }
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        view = controlView
        lastFrame = cellFrame
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let appearance = controlView?.effectiveAppearance ?? NSApp.effectiveAppearance
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // The text view is flipped, so this context runs y-down, which is what Cards expects.
        drawCard(ctx, in: cellFrame.insetBy(dx: 0, dy: margin), dark: dark)
    }

    func redraw() {
        guard let view else { return }
        view.setNeedsDisplay(lastFrame)
    }
}

/// Journal's song card: tinted in the color of the app it plays in, the app's icon in the corner,
/// the cover on the right.
final class SongCardCell: CardCell {
    private let song: Song
    private var cover: CGImage?
    private var coverPixels: CGFloat = 0

    init(song: Song) {
        self.song = song
        super.init(textCell: "")
    }

    required init(coder: NSCoder) { fatalError() }

    private var titleFont: NSFont { .systemFont(ofSize: pointSize - 2, weight: .semibold) }
    private var subtitleFont: NSFont { .systemFont(ofSize: pointSize - 3) }

    override var margin: CGFloat { Cards.songMargin }
    override func cardHeight() -> CGFloat { Cards.songHeight(title: titleFont, subtitle: subtitleFont) }

    override func drawCard(_ ctx: CGContext, in rect: CGRect, dark: Bool) {
        let scale = view?.window?.backingScaleFactor ?? 2
        let side = rect.height - 20
        if cover == nil || coverPixels < side * scale * 0.9 { loadCover(pixels: side * scale) }
        let podcast = song.kind == "episode"
        let icon = MainActor.assumeIsolated { AppIcons.icon(for: song) }
        Cards.drawSong(ctx, in: rect, song: song, dark: dark, title: titleFont, subtitle: subtitleFont,
                       cover: cover, icon: icon) { badge in
            drawSymbol(podcast ? "antenna.radiowaves.left.and.right" : "music.note", in: badge, scale: 0.5)
        }
    }

    /// From the saved cover, downsampled to the pixels on screen; fetched first if it isn't saved yet.
    private func loadCover(pixels: CGFloat) {
        let song = self.song
        guard let file = MainActor.assumeIsolated({ CoverStore.shared.file(for: song) }) else { return }
        guard FileManager.default.fileExists(atPath: file.path) else {
            MainActor.assumeIsolated {
                CoverStore.shared.fetch(song) { [weak self] in self?.redraw() }
            }
            return
        }
        guard let src = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: Int(ceil(pixels)),
              ] as CFDictionary) else { return }
        cover = cg
        coverPixels = CGFloat(max(cg.width, cg.height))
    }
}

/// Journal's place banner: a white pin on a red disc, then "Place · City".
final class PlaceBannerCell: CardCell {
    private let place: Place

    init(place: Place) {
        self.place = place
        super.init(textCell: "")
    }

    required init(coder: NSCoder) { fatalError() }

    override var margin: CGFloat { Cards.placeMargin }
    override func cardHeight() -> CGFloat { Cards.placeHeight(fontSize: pointSize) }

    override func drawCard(_ ctx: CGContext, in rect: CGRect, dark: Bool) {
        Cards.drawPlace(ctx, in: rect, place: place, dark: dark,
                        bold: NSFont.systemFont(ofSize: pointSize - 3, weight: .semibold),
                        regular: NSFont.systemFont(ofSize: pointSize - 3)) { disc in
            drawSymbol("mappin", in: disc, scale: 0.46)
        }
    }
}

/// A white SF Symbol centered in `rect` (in the flipped text view), `scale` of its width.
private func drawSymbol(_ name: String, in rect: CGRect, scale: CGFloat) {
    guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: rect.width * scale, weight: .bold).applying(.init(paletteColors: [.white])))
    else { return }
    let s = symbol.size
    symbol.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
}

/// The icons of the apps a song plays in (Spotify, Music, Podcasts), straight from the installed
/// apps, trimmed to the rounded square. A few KB each, kept for the app's life.
@MainActor
enum AppIcons {
    private static var cache: [String: CGImage] = [:]
    private static var missing: Set<String> = []

    static func icon(for song: Song) -> CGImage? {
        let id = song.service == .spotify ? "com.spotify.client" : song.kind == "episode" ? "com.apple.podcasts" : "com.apple.Music"
        if let icon = cache[id] { return icon }
        guard !missing.contains(id) else { return nil }
        var rect = NSRect(x: 0, y: 0, width: 64, height: 64)
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
              let full = NSWorkspace.shared.icon(forFile: app.path).cgImage(forProposedRect: &rect, context: nil, hints: nil)
        else { missing.insert(id); return nil }
        // macOS icons sit in the middle 208/256 of their canvas.
        let w = CGFloat(full.width), inset = (w * 24 / 256).rounded()
        let icon = full.cropping(to: CGRect(x: inset, y: inset, width: w - inset * 2, height: w - inset * 2)) ?? full
        cache[id] = icon
        return icon
    }
}

/// Album covers come from the song's link (Spotify or Apple); the note itself only holds the link.
/// A copy is kept in ~/Library/Caches (not the journal folder) so cards show instantly and
/// offline. If macOS clears it, or on another Mac, the cover is fetched again: no sign-in.
@MainActor
final class CoverStore {
    static let shared = CoverStore()
    private var waiting: [String: [() -> Void]] = [:]

    private let folder: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Unspool", isDirectory: true)
        .appendingPathComponent("covers", isDirectory: true)

    func file(for song: Song) -> URL? { folder?.appendingPathComponent("\(song.cacheKey).jpg") }

    /// Uses an image already on disk (macOS's Now Playing artwork) as this song's cover.
    func adopt(_ image: URL, for song: Song) {
        guard let file = file(for: song) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.copyItem(at: image, to: file)
    }

    func fetch(_ song: Song, then done: @escaping @MainActor () -> Void) {
        guard let file = file(for: song) else { return }
        let key = song.cacheKey
        if waiting[key] != nil { waiting[key]!.append(done); return }
        waiting[key] = [done]
        let finish: @Sendable (Data?) -> Void = { data in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let data, NSImage(data: data) != nil {
                        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? data.write(to: file, options: .atomic)
                    }
                    let callbacks = self.waiting.removeValue(forKey: key) ?? []
                    if FileManager.default.fileExists(atPath: file.path) { callbacks.forEach { $0() } }
                }
            }
        }
        Task.detached {
            guard let cover = await CoverLookup.coverURL(for: song),
                  let (data, _) = try? await URLSession.shared.data(from: cover) else { finish(nil); return }
            finish(data)
        }
    }
}

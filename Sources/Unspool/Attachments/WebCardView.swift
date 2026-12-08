import AppKit
import UnspoolCore
import ImageIO
import LinkPresentation

/// A watched video or a pasted link in the text: one U+FFFC character drawn as a card; on disk its
/// `▶️ [Title — Channel](url)` / `🔗 [Title — site](url)` line. A click opens the link.
final class WebAttachment: NSTextAttachment {
    let web: WebCard

    @MainActor
    init(web: WebCard) {
        self.web = web
        super.init(data: nil, ofType: nil)
        attachmentCell = WebCardCell(web: web)
    }

    required init?(coder: NSCoder) { fatalError() }

    var markdown: String { web.markdown }

    @MainActor func open() { NSWorkspace.shared.open(web.url) }
}

final class WebCardCell: CardCell {
    private let web: WebCard
    private var picture: CGImage?
    private var icon: CGImage?
    private var loadedPixels: CGFloat = 0

    private var saved: NSObjectProtocol?

    init(web: WebCard) {
        self.web = web
        super.init(textCell: "")
        // The card can show up before its picture does (the title comes back first): draw again once it's saved.
        let key = web.cacheKey
        saved = NotificationCenter.default.addObserver(forName: LinkPreviews.saved, object: nil, queue: .main) { [weak self] n in
            guard (n.userInfo?["key"] as? String) == key else { return }
            MainActor.assumeIsolated {
                self?.picture = nil
                self?.loadedPixels = 0
                self?.redraw()
            }
        }
    }

    deinit { if let saved { NotificationCenter.default.removeObserver(saved) } }

    required init(coder: NSCoder) { fatalError() }

    private var titleFont: NSFont { .systemFont(ofSize: pointSize - 2, weight: .semibold) }
    private var subtitleFont: NSFont { .systemFont(ofSize: pointSize - 3) }

    override var margin: CGFloat { Cards.songMargin }
    override func cardHeight() -> CGFloat { Cards.songHeight(title: titleFont, subtitle: subtitleFont) }

    override func drawCard(_ ctx: CGContext, in rect: CGRect, dark: Bool) {
        let scale = view?.window?.backingScaleFactor ?? 2
        let height = (rect.height - 20) * scale
        if picture == nil || loadedPixels < height * 0.9 { load(pixels: height * 16 / 9) }
        let isLink = web.kind == .link
        Cards.drawWeb(ctx, in: rect, web: web, dark: dark, title: titleFont, subtitle: subtitleFont,
                      picture: picture, icon: icon) { badge in
            // No site icon: a plain play or link symbol on a gray square.
            let path = CGPath(roundedRect: badge, cornerWidth: badge.width * 0.225, cornerHeight: badge.width * 0.225, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(NSColor.systemGray.cgColor)
            ctx.fillPath()
            drawWhiteSymbol(isLink ? "link" : "play.fill", in: badge, scale: 0.5)
        }
    }

    private func load(pixels: CGFloat) {
        let web = self.web
        let files = MainActor.assumeIsolated { LinkPreviews.shared.files(for: web) }
        guard let files else { return }
        if !FileManager.default.fileExists(atPath: files.picture.path), !FileManager.default.fileExists(atPath: files.icon.path) {
            MainActor.assumeIsolated {
                // Once per launch: a page without a picture or icon shouldn't be asked again on every redraw.
                guard !LinkPreviews.shared.tried.contains(web.cacheKey) else { return }
                LinkPreviews.shared.fetch(web.url, key: web.cacheKey) { [weak self] _ in self?.redraw() }
            }
            return
        }
        picture = Self.thumbnail(files.picture, pixels: pixels)
        icon = Self.thumbnail(files.icon, pixels: 64)
        loadedPixels = picture.map { CGFloat(max($0.width, $0.height)) } ?? pixels
    }

    private static func thumbnail(_ file: URL, pixels: CGFloat) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(ceil(pixels)),
        ] as CFDictionary)
    }
}

/// A white SF Symbol centered in `rect` (in the flipped text view), `scale` of its width.
private func drawWhiteSymbol(_ name: String, in rect: CGRect, scale: CGFloat) {
    guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: rect.width * scale, weight: .bold).applying(.init(paletteColors: [.white])))
    else { return }
    let s = symbol.size
    symbol.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
}

/// Page titles, pictures and site icons, the way Messages previews links (LinkPresentation).
/// Pictures and icons are kept in ~/Library/Caches (never the journal folder) so cards show
/// instantly and offline; if macOS clears them, they're fetched again from the link.
@MainActor
final class LinkPreviews {
    static let shared = LinkPreviews()

    struct Preview {
        var title: String?
    }

    /// Posted (userInfo "key") once a link's picture and icon are on disk.
    static let saved = Notification.Name("LinkPreviewSaved")

    private var waiting: [String: [(Preview) -> Void]] = [:]
    private(set) var tried: Set<String> = []

    private let folder: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Unspool", isDirectory: true)
        .appendingPathComponent("links", isDirectory: true)

    func files(for web: WebCard) -> (picture: URL, icon: URL)? { files(key: web.cacheKey) }

    /// Uses an image already on disk (macOS's Now Playing artwork) as this card's picture.
    func adoptPicture(_ image: URL, for web: WebCard) {
        guard let file = files(for: web)?.picture else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.copyItem(at: image, to: file)
    }

    private func files(key: String) -> (picture: URL, icon: URL)? {
        guard let folder else { return nil }
        return (folder.appendingPathComponent("\(key).jpg"), folder.appendingPathComponent("\(key)-icon.png"))
    }

    /// Fetches the page once (callers asking for the same key meanwhile wait for that fetch),
    /// saves its picture and icon, and hands back its title.
    func fetch(_ url: URL, key: String, then done: @escaping @MainActor (Preview) -> Void) {
        guard let files = files(key: key) else { done(Preview()); return }
        if waiting[key] != nil { waiting[key]!.append(done); return }
        waiting[key] = [done]
        tried.insert(key)
        let provider = LPMetadataProvider()
        provider.timeout = 12
        provider.startFetchingMetadata(for: url) { meta, _ in
            let title = meta?.title
            let imageProvider = meta?.imageProvider
            let iconProvider = meta?.iconProvider
            // The title is enough to make the card: hand it back now, and the picture follows.
            Task { @MainActor in
                let callbacks = LinkPreviews.shared.waiting.removeValue(forKey: key) ?? []
                callbacks.forEach { $0(Preview(title: title)) }
            }
            Task.detached {
                async let picture = Self.loadImage(imageProvider)
                async let icon = Self.loadImage(iconProvider)
                let (p, i) = await (picture, icon)
                try? FileManager.default.createDirectory(at: files.picture.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let p, let data = Self.encode(p, maxPixels: 720, type: .jpeg) { try? data.write(to: files.picture, options: .atomic) }
                if let i, let data = Self.encode(i, maxPixels: 96, type: .png) { try? data.write(to: files.icon, options: .atomic) }
                await MainActor.run { NotificationCenter.default.post(name: LinkPreviews.saved, object: nil, userInfo: ["key": key]) }
            }
        }
    }

    /// Downloads a picture straight from a known address (YouTube's thumbnail), quicker than reading the page.
    func savePicture(from remote: URL, key: String) {
        guard let files = files(key: key) else { return }
        Task.detached {
            guard let (data, response) = try? await URLSession.shared.data(from: remote),
                  (response as? HTTPURLResponse)?.statusCode == 200, let image = NSImage(data: data),
                  let jpeg = Self.encode(image, maxPixels: 720, type: .jpeg) else { return }
            try? FileManager.default.createDirectory(at: files.picture.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? jpeg.write(to: files.picture, options: .atomic)
            await MainActor.run { NotificationCenter.default.post(name: LinkPreviews.saved, object: nil, userInfo: ["key": key]) }
        }
    }

    private nonisolated static func loadImage(_ provider: NSItemProvider?) async -> NSImage? {
        guard let provider, provider.canLoadObject(ofClass: NSImage.self) else { return nil }
        return await withCheckedContinuation { cont in
            _ = provider.loadObject(ofClass: NSImage.self) { object, _ in
                nonisolated(unsafe) let image = object as? NSImage
                cont.resume(returning: image)
            }
        }
    }

    /// Downsized, so a 4K thumbnail doesn't sit in the cache (or in memory) at full size.
    private nonisolated static func encode(_ image: NSImage, maxPixels: CGFloat, type: NSBitmapImageRep.FileType) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let s = min(1, maxPixels / max(w, h))
        let size = CGSize(width: max(1, (w * s).rounded()), height: max(1, (h * s).rounded()))
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(origin: .zero, size: size))
        guard let small = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: small).representation(using: type, properties: type == .jpeg ? [.compressionFactor: 0.8] : [:])
    }
}

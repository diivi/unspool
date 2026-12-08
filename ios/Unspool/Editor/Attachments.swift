import UnspoolCore
import ImageIO
import PencilKit
import UIKit
import UniformTypeIdentifiers

extension NSAttributedString.Key {
    /// Target name of a [[wiki link]], set by the markdown styler.
    static let unspoolLink = NSAttributedString.Key("UnspoolLink")
}

/// An attachment that stands for one piece of markdown on disk.
protocol MarkdownAttachment: NSTextAttachment {
    var markdown: String { get }
}

private func fontSize(at index: Int, in container: NSTextContainer?) -> CGFloat {
    guard let storage = container?.layoutManager?.textStorage, index < storage.length,
          let font = storage.attribute(.font, at: index, effectiveRange: nil) as? UIFont else { return Settings.fontSize }
    return font.pointSize
}

// MARK: Images

/// An inline image at column width (or the `|width` asked for), never upscaled, with soft corners.
/// The size comes from the file's metadata; the bitmap is decoded only when drawn, at the pixels
/// on screen, and dropped with the attachment when another entry opens.
final class ImageAttachment: NSTextAttachment, MarkdownAttachment {
    let name: String
    var width: CGFloat?
    let url: URL
    private let pixelSize: CGSize
    private var rendered: (key: String, image: UIImage)?
    /// A handwriting page: shown at full height, and written on in place.
    let isPage: Bool
    /// While a page is being written on: its height so far, in page points (the canvas sits on top).
    var livePageHeight: CGFloat?
    static let padding: CGFloat = 10
    static let maxHeight: CGFloat = 520

    static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tif", "tiff", "bmp"]

    init?(name: String, width: CGFloat?, url: URL) {
        guard Self.extensions.contains(url.pathExtension.lowercased()),
              let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              var w = props[kCGImagePropertyPixelWidth] as? CGFloat, var h = props[kCGImagePropertyPixelHeight] as? CGFloat,
              w > 0, h > 0 else { return nil }
        if (5...8).contains(props[kCGImagePropertyOrientation] as? Int ?? 1) { swap(&w, &h) }
        self.name = name
        self.width = width
        self.url = url
        pixelSize = CGSize(width: w, height: h)
        isPage = Handwriting.isPage(url)
        super.init(data: nil, ofType: nil)
    }

    /// The picture's size in points (pictures are saved at 2×).
    var pointSize: CGSize { CGSize(width: pixelSize.width / 2, height: pixelSize.height / 2) }

    required init?(coder: NSCoder) { fatalError() }

    var markdown: String { width.map { "![[\(name)|\(Int($0))]]" } ?? "![[\(name)]]" }

    func displaySize(maxWidth: CGFloat) -> CGSize {
        // Screenshots and photos are taken at 2–3× the points they cover: never show them bigger.
        let natural = pixelSize.width / 2
        var w = min(width ?? .infinity, natural, maxWidth)
        if isPage {
            let height = livePageHeight ?? pointSize.height
            return CGSize(width: floor(w), height: floor(w * height / pointSize.width))
        }
        var h = w * pixelSize.height / pixelSize.width
        if h > Self.maxHeight { h = Self.maxHeight; w = h * pixelSize.width / pixelSize.height }
        return CGSize(width: floor(w), height: floor(h))
    }

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect,
                                   glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
        let s = displaySize(maxWidth: max(40, lineFrag.width - 4))
        return CGRect(x: 0, y: 0, width: s.width, height: s.height + Self.padding * 2)
    }

    override func image(forBounds imageBounds: CGRect, textContainer: NSTextContainer?, characterIndex charIndex: Int) -> UIImage? {
        let traits = UITraitCollection.current
        // The live canvas draws the page while it's being written on.
        if livePageHeight != nil { return UIImage() }
        let key = "\(imageBounds.size)-\(traits.userInterfaceStyle.rawValue)"
        if let rendered, rendered.key == key { return rendered.image }
        if isPage, let image = renderPage(in: CGRect(origin: .zero, size: imageBounds.size).insetBy(dx: 0, dy: Self.padding),
                                          size: imageBounds.size, traits: traits) {
            rendered = (key, image)
            return image
        }
        let scale = traits.displayScale > 0 ? traits.displayScale : 3
        let rect = CGRect(origin: .zero, size: imageBounds.size).insetBy(dx: 0, dy: Self.padding)
        let decoded = decode(maxPixels: max(rect.width, rect.height) * scale)
        let format = UIGraphicsImageRendererFormat(for: traits)
        let image = UIGraphicsImageRenderer(size: imageBounds.size, format: format).image { _ in
            UIBezierPath(roundedRect: rect, cornerRadius: 8).addClip()
            if let decoded {
                decoded.draw(in: rect)
            } else {
                Theme.card.resolvedColor(with: traits).setFill()
                UIRectFill(rect)
            }
        }
        rendered = (key, image)
        return image
    }

    /// A handwriting page drawn from its strokes, in the current light or dark look: no paper,
    /// just the ink on the note's background (PencilKit turns black ink white in dark mode).
    /// nil if the strokes can't be read: the saved picture shows instead.
    private func renderPage(in rect: CGRect, size: CGSize, traits: UITraitCollection) -> UIImage? {
        let drawing = Handwriting.drawing(for: url, pageHeight: pointSize.height)
        guard !drawing.strokes.isEmpty else { return nil }
        let scale = rect.width / pointSize.width
        var ink = UIImage()
        traits.performAsCurrent {
            ink = drawing.image(from: CGRect(origin: .zero, size: pointSize), scale: traits.displayScale * scale)
        }
        let format = UIGraphicsImageRendererFormat(for: traits)
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            ink.draw(in: rect)
        }
    }

    private func decode(maxPixels: CGFloat) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: Int(ceil(maxPixels)),
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: Other files

/// A card for any other file (a voice note, a PDF, a video), or one that's missing.
final class FileAttachment: NSTextAttachment, MarkdownAttachment {
    let name: String
    let url: URL
    var width: CGFloat?
    private var rendered: (key: String, image: UIImage)?

    init(name: String, width: CGFloat?, url: URL) {
        self.name = name
        self.width = width
        self.url = url
        super.init(data: nil, ofType: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    var markdown: String { width.map { "![[\(name)|\(Int($0))]]" } ?? "![[\(name)]]" }
    var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    private var symbol: String {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return "doc" }
        if type.conforms(to: .audio) { return "waveform" }
        if type.conforms(to: .movie) { return "play.rectangle" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .image) { return "photo" }
        return "doc"
    }

    private var detail: String {
        if !exists {
            let placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
            return FileManager.default.fileExists(atPath: placeholder.path) ? "Downloading from iCloud…" : "Missing"
        }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .audio) { return "Voice note · \(size)" }
        return size
    }

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect,
                                   glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
        let size = fontSize(at: charIndex, in: textContainer)
        return CGRect(x: 0, y: 0, width: min(lineFrag.width - 4, 340), height: (size * 3.4).rounded() + 16)
    }

    override func image(forBounds imageBounds: CGRect, textContainer: NSTextContainer?, characterIndex charIndex: Int) -> UIImage? {
        let traits = UITraitCollection.current
        let size = fontSize(at: charIndex, in: textContainer)
        let key = "\(imageBounds.size)-\(traits.userInterfaceStyle.rawValue)-\(exists)"
        if let rendered, rendered.key == key { return rendered.image }
        let image = UIGraphicsImageRenderer(size: imageBounds.size, format: UIGraphicsImageRendererFormat(for: traits)).image { _ in
            let card = CGRect(origin: .zero, size: imageBounds.size).insetBy(dx: 0.5, dy: 8.5)
            let path = UIBezierPath(roundedRect: card, cornerRadius: 10)
            Theme.card.resolvedColor(with: traits).setFill()
            path.fill()
            Theme.cardBorder.resolvedColor(with: traits).setStroke()
            path.lineWidth = 1
            path.stroke()
            let icon = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size * 1.1, weight: .regular))?
                .withTintColor(Theme.secondary.resolvedColor(with: traits), renderingMode: .alwaysOriginal)
            let iconBox = CGRect(x: card.minX + 12, y: card.midY - size, width: size * 2, height: size * 2)
            if let icon {
                icon.draw(in: CGRect(x: iconBox.midX - icon.size.width / 2, y: iconBox.midY - icon.size.height / 2,
                                     width: icon.size.width, height: icon.size.height))
            }
            let x = iconBox.maxX + 10
            let truncate = NSMutableParagraphStyle()
            truncate.lineBreakMode = .byTruncatingMiddle
            let titleFont = UIFont.systemFont(ofSize: size - 1, weight: .semibold)
            let detailFont = UIFont.systemFont(ofSize: size - 3)
            let top = card.midY - (titleFont.lineHeight + detailFont.lineHeight + 2) / 2
            (name as NSString).draw(with: CGRect(x: x, y: top, width: card.maxX - x - 12, height: titleFont.lineHeight),
                                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                    attributes: [.font: titleFont, .foregroundColor: Theme.text.resolvedColor(with: traits), .paragraphStyle: truncate],
                                    context: nil)
            (detail as NSString).draw(with: CGRect(x: x, y: top + titleFont.lineHeight + 2, width: card.maxX - x - 12, height: detailFont.lineHeight),
                                      options: [.usesLineFragmentOrigin], attributes: [.font: detailFont, .foregroundColor: Theme.secondary.resolvedColor(with: traits)],
                                      context: nil)
        }
        rendered = (key, image)
        return image
    }
}

// MARK: Songs and places, the way Apple's Journal shows them (drawn by UnspoolCore's Cards, like the Mac)

private func symbol(_ name: String, size: CGFloat, weight: UIImage.SymbolWeight = .semibold, color: UIColor) -> UIImage? {
    UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))?
        .withTintColor(color, renderingMode: .alwaysOriginal)
}

/// Draws a white symbol centered in `rect`, `scale` of its width.
private func drawSymbol(_ name: String, in rect: CGRect, scale: CGFloat) {
    guard let g = symbol(name, size: rect.width * scale, weight: .bold, color: .white) else { return }
    g.draw(at: CGPoint(x: rect.midX - g.size.width / 2, y: rect.midY - g.size.height / 2))
}

/// On disk it's the `🎵 [Title — Artist](link)` line.
final class SongAttachment: NSTextAttachment, MarkdownAttachment {
    let song: Song
    private var rendered: (key: String, image: UIImage)?

    init(song: Song) {
        self.song = song
        super.init(data: nil, ofType: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    var markdown: String { song.markdown }

    private static func fonts(_ size: CGFloat) -> (UIFont, UIFont) {
        (.systemFont(ofSize: size - 2, weight: .semibold), .systemFont(ofSize: size - 3))
    }

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect,
                                   glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
        let (title, sub) = Self.fonts(fontSize(at: charIndex, in: textContainer))
        let height = Cards.songHeight(title: title as CTFont, subtitle: sub as CTFont) + Cards.songMargin * 2
        return CGRect(x: 0, y: 0, width: Cards.width(forLine: lineFrag.width - 4), height: height)
    }

    override func image(forBounds imageBounds: CGRect, textContainer: NSTextContainer?, characterIndex charIndex: Int) -> UIImage? {
        let traits = UITraitCollection.current
        let song = self.song
        let (cover, icon) = MainActor.assumeIsolated {
            (CoverStore.shared.image(for: song), song.service == .spotify ? AppIcons.image("spotify") : nil)
        }
        let key = "\(imageBounds.size)-\(traits.userInterfaceStyle.rawValue)-\(cover != nil)-\(icon != nil)"
        if let rendered, rendered.key == key { return rendered.image }
        if cover == nil { MainActor.assumeIsolated { CoverStore.shared.fetch(song) } }
        let (title, sub) = Self.fonts(fontSize(at: charIndex, in: textContainer))
        let podcast = song.kind == "episode"
        let image = UIGraphicsImageRenderer(size: imageBounds.size, format: UIGraphicsImageRendererFormat(for: traits)).image { r in
            let card = CGRect(origin: .zero, size: imageBounds.size).insetBy(dx: 0, dy: Cards.songMargin)
            Cards.drawSong(r.cgContext, in: card, song: song, dark: traits.userInterfaceStyle == .dark, title: title as CTFont,
                           subtitle: sub as CTFont, cover: cover?.cgImage, icon: icon?.cgImage) { rect in
                drawSymbol(podcast ? "antenna.radiowaves.left.and.right" : "music.note", in: rect, scale: 0.5)
            }
        }
        rendered = (key, image)
        return image
    }

    /// Spotify songs open in the Spotify app when it's installed; Apple links open Music or Podcasts.
    @MainActor func open() {
        if let app = song.appURL, UIApplication.shared.canOpenURL(app) {
            UIApplication.shared.open(app)
        } else {
            UIApplication.shared.open(song.link)
        }
    }
}

/// On disk it's the `📍 [Name, City](https://maps.apple.com/?ll=…)` line. Tapping opens Maps.
final class PlaceAttachment: NSTextAttachment, MarkdownAttachment {
    let place: Place
    private var rendered: (key: String, image: UIImage)?

    init(place: Place) {
        self.place = place
        super.init(data: nil, ofType: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    var markdown: String { place.markdown }

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect,
                                   glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
        let h = Cards.placeHeight(fontSize: fontSize(at: charIndex, in: textContainer))
        return CGRect(x: 0, y: 0, width: Cards.width(forLine: lineFrag.width - 4), height: h + Cards.placeMargin * 2)
    }

    override func image(forBounds imageBounds: CGRect, textContainer: NSTextContainer?, characterIndex charIndex: Int) -> UIImage? {
        let traits = UITraitCollection.current
        let key = "\(imageBounds.size)-\(traits.userInterfaceStyle.rawValue)"
        if let rendered, rendered.key == key { return rendered.image }
        let size = fontSize(at: charIndex, in: textContainer)
        let place = self.place
        let image = UIGraphicsImageRenderer(size: imageBounds.size, format: UIGraphicsImageRendererFormat(for: traits)).image { r in
            let bar = CGRect(origin: .zero, size: imageBounds.size).insetBy(dx: 0, dy: Cards.placeMargin)
            Cards.drawPlace(r.cgContext, in: bar, place: place, dark: traits.userInterfaceStyle == .dark,
                            bold: UIFont.systemFont(ofSize: size - 3, weight: .semibold) as CTFont,
                            regular: UIFont.systemFont(ofSize: size - 3) as CTFont) { disc in
                drawSymbol("mappin", in: disc, scale: 0.46)
            }
        }
        rendered = (key, image)
        return image
    }
}

/// Real app icons, as Apple's suggestions hand them over (kept in Caches).
@MainActor
enum AppIcons {
    private static let folder = URL.cachesDirectory.appendingPathComponent("app-icons", isDirectory: true)
    private static var memory: [String: UIImage] = [:]

    static func image(_ name: String) -> UIImage? {
        if let hit = memory[name] { return hit }
        guard let image = UIImage(contentsOfFile: folder.appendingPathComponent(name + ".png").path) else { return nil }
        memory[name] = image
        return image
    }

    static func keep(_ url: URL, as name: String) {
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data), let png = image.pngData() else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? png.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
        memory[name] = image
    }

    /// Spotify's icon is largely its green. Nil when the icon can't be read.
    nonisolated static func looksLikeSpotify(_ url: URL) -> Bool? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 24,
              ] as CFDictionary) else { return nil }
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var green = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
            if g > 140, g - r > 80, g - b > 50 { green += 1 }
        }
        return green > side * side / 12
    }
}

/// Album covers, cached in Caches (never in the journal: the note only holds the link).
@MainActor
final class CoverStore {
    static let shared = CoverStore()
    static let loaded = Notification.Name("UnspoolCoverLoaded")
    private var fetching = Set<String>()
    private var memory = NSCache<NSString, UIImage>()

    private let folder = URL.cachesDirectory.appendingPathComponent("covers", isDirectory: true)

    private func file(for song: Song) -> URL { folder.appendingPathComponent("\(song.cacheKey).jpg") }

    func image(for song: Song) -> UIImage? {
        if let hit = memory.object(forKey: song.cacheKey as NSString) { return hit }
        let url = file(for: song)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 300,
              ] as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg)
        memory.setObject(image, forKey: song.cacheKey as NSString)
        return image
    }

    /// A cover handed over with the song (Apple's suggestions include it).
    func store(_ data: Data, for song: Song) {
        guard UIImage(data: data) != nil else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file(for: song), options: .atomic)
        memory.removeObject(forKey: song.cacheKey as NSString)
        NotificationCenter.default.post(name: Self.loaded, object: song.cacheKey)
    }

    func fetch(_ song: Song) {
        let key = song.cacheKey
        guard !fetching.contains(key) else { return }
        fetching.insert(key)
        let file = file(for: song), folder = folder
        Task {
            defer { fetching.remove(key) }
            guard let cover = await CoverLookup.coverURL(for: song),
                  let (data, _) = try? await URLSession.shared.data(from: cover), UIImage(data: data) != nil else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            NotificationCenter.default.post(name: Self.loaded, object: key)
        }
    }
}

// MARK: Codec

/// Converts between the markdown body on disk and the attributed text in the editor.
@MainActor
enum DocumentCodec {
    static func attributed(fromMarkdown body: String, vault: Vault, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let out = NSMutableAttributedString(string: body, attributes: attributes)
        var swaps: [(NSRange, NSTextAttachment)] = []
        for link in LinkParser.links(in: body) where link.isEmbed && Vault.isAttachmentName(link.target) {
            swaps.append((link.range, attachment(name: link.target, width: width(from: link.alias), vault: vault)))
        }
        for (range, song) in Song.lines(in: body) { swaps.append((range, SongAttachment(song: song))) }
        for (range, place) in Place.lines(in: body) { swaps.append((range, PlaceAttachment(place: place))) }
        for (range, a) in swaps.sorted(by: { $0.0.location > $1.0.location }) {
            out.replaceCharacters(in: range, with: string(for: a, attributes: attributes))
        }
        return out
    }

    static func attachment(name: String, width: CGFloat?, vault: Vault) -> NSTextAttachment {
        let url = vault.attachmentURL(named: name)
        return ImageAttachment(name: name, width: width, url: url) ?? FileAttachment(name: name, width: width, url: url)
    }

    static func string(for attachment: NSTextAttachment, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let s = NSMutableAttributedString(attachment: attachment)
        s.addAttributes(attributes, range: NSRange(location: 0, length: s.length))
        return s
    }

    static func markdown(from s: NSAttributedString, range: NSRange? = nil) -> String {
        let r = range ?? NSRange(location: 0, length: s.length)
        guard r.length > 0 else { return "" }
        var out = ""
        s.enumerateAttribute(.attachment, in: r) { value, sub, _ in
            if let a = value as? MarkdownAttachment {
                out += String(repeating: a.markdown, count: sub.length)
            } else {
                out += (s.string as NSString).substring(with: sub).replacingOccurrences(of: "\u{FFFC}", with: "")
            }
        }
        return out
    }

    private static func width(from alias: String?) -> CGFloat? {
        guard let alias, let w = Double(alias.trimmingCharacters(in: .whitespaces).split(separator: "x").first ?? ""), w > 0 else { return nil }
        return CGFloat(w)
    }
}

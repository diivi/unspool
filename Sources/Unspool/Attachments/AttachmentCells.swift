import AppKit
import ImageIO
import QuickLookThumbnailing

@MainActor
enum AttachmentCells {
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tif", "tiff", "bmp"]

    static func cell(for name: String, url: URL, attachment: UnspoolAttachment) -> NSTextAttachmentCell {
        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext), FileManager.default.fileExists(atPath: url.path),
           let cell = ImageAttachmentCell(url: url, attachment: attachment) {
            return cell
        }
        if VideoAttachmentCell.extensions.contains(ext), FileManager.default.fileExists(atPath: url.path) {
            return VideoAttachmentCell(url: url, attachment: attachment)
        }
        if ext == "pdf", FileManager.default.fileExists(atPath: url.path) {
            return PDFAttachmentCell(url: url, attachment: attachment)
        }
        if AudioAttachmentCell.extensions.contains(ext), FileManager.default.fileExists(atPath: url.path) {
            return AudioAttachmentCell(url: url, name: name, attachment: attachment)
        }
        return FileAttachmentCell(url: url, name: name)
    }
}

/// Inline image at column width (or the `|width` asked for), never upscaled.
/// Size comes from ImageIO metadata (no decode). The bitmap is decoded on first
/// draw, downsampled to exactly the pixels on screen, and freed with the cell
/// when another entry is opened.
final class ImageAttachmentCell: NSTextAttachmentCell {
    let url: URL
    private let pixelSize: NSSize
    private let naturalWidth: CGFloat
    /// EXIF orientation 1 (or none): can decode at 1/2, 1/4, 1/8 size directly.
    private let upright: Bool
    private var decoded: NSImage?
    private var decodedPixels: CGFloat = 0
    /// A handwriting page from the iPhone or iPad: drawn from its strokes, in the window's look.
    private let isPage: Bool
    private var ink: (key: String, image: CGImage)?
    private static let padding: CGFloat = 10
    private static let maxHeight: CGFloat = 560

    init?(url: URL, attachment: UnspoolAttachment) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              var w = props[kCGImagePropertyPixelWidth] as? CGFloat, var h = props[kCGImagePropertyPixelHeight] as? CGFloat,
              w > 0, h > 0 else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        if (5...8).contains(orientation) { swap(&w, &h) }
        upright = orientation == 1
        let dpi = props[kCGImagePropertyDPIWidth] as? CGFloat ?? 72
        self.url = url
        pixelSize = NSSize(width: w, height: h)
        isPage = HandwritingPage.isPage(url)
        // Retina screenshots (144 dpi) show at half their pixel size, like everywhere else on the
        // Mac. Handwriting pages are saved at 2× too.
        naturalWidth = dpi >= 144 || isPage ? w / 2 : w
        super.init(imageCell: nil)
        self.attachment = attachment
    }

    required init(coder: NSCoder) { fatalError() }

    private func displaySize(maxWidth: CGFloat) -> NSSize {
        // Full Width: as wide as the column allows (still never upscaled); otherwise its own `|width`,
        // or, without one, the cards' width, so pictures and cards make one column.
        let (layout, cards) = MainActor.assumeIsolated { (Settings.cardLayout, Settings.cardWidth) }
        let requested = layout == "full" ? naturalWidth : (attachment as? UnspoolAttachment)?.width ?? min(naturalWidth, cards)
        var w = min(requested, naturalWidth, maxWidth)
        var h = w * pixelSize.height / pixelSize.width
        if h > Self.maxHeight, !isPage { h = Self.maxHeight; w = h * pixelSize.width / pixelSize.height }
        return NSSize(width: floor(w), height: floor(h))
    }

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
                            glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let size = displaySize(maxWidth: max(40, lineFrag.width - 2))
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
        if isPage, let image = pageInk(width: rect.width, scale: scale, appearance: controlView?.effectiveAppearance ?? NSApp.effectiveAppearance),
           let ctx = NSGraphicsContext.current?.cgContext {
            // The text view is flipped: draw the bitmap upright.
            ctx.saveGState()
            ctx.translateBy(x: rect.minX, y: rect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
            ctx.restoreGState()
            return
        }
        let needed = max(rect.width, rect.height) * scale
        if decoded == nil || decodedPixels < needed * 0.9 { decode(maxPixels: needed) }
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        if let decoded {
            decoded.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            Theme.card.setFill()
            path.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func pageInk(width: CGFloat, scale: CGFloat, appearance: NSAppearance) -> CGImage? {
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let key = "\(width)-\(scale)-\(dark)"
        if let ink, ink.key == key { return ink.image }
        let page = CGSize(width: pixelSize.width / 2, height: pixelSize.height / 2)
        guard let image = HandwritingPage.ink(for: url, pageSize: page, width: width, scale: scale, dark: dark) else { return nil }
        ink = (key, image)
        return image
    }

    private func decode(maxPixels: CGFloat) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return }
        // Upright images: let the decoder skip pixels (JPEG/HEIC/PNG support 2, 4, 8), so the
        // full-size bitmap never exists. Peak drops by roughly two thirds.
        let largest = max(pixelSize.width, pixelSize.height)
        var factor = 1
        while factor < 8, largest / CGFloat(factor * 2) >= maxPixels { factor *= 2 }
        if upright, factor > 1,
           let cg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceSubsampleFactor: factor,
                                                             kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
            decoded = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            decodedPixels = CGFloat(max(cg.width, cg.height))
            return
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(ceil(maxPixels)),
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return }
        decoded = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        decodedPixels = CGFloat(max(cg.width, cg.height))
    }
}

/// A card for any other file (or a missing one): thumbnail or icon, name, size.
final class FileAttachmentCell: NSTextAttachmentCell {
    let url: URL
    let name: String
    private let exists: Bool
    private let subtitle: String
    private var thumbnail: NSImage?
    private var requested = false
    private weak var view: NSView?
    private var lastFrame = NSRect.zero

    init(url: URL, name: String) {
        self.url = url
        self.name = name
        exists = FileManager.default.fileExists(atPath: url.path)
        if exists {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .localizedTypeDescriptionKey])
            let size = ByteCountFormatter.string(fromByteCount: Int64(values?.fileSize ?? 0), countStyle: .file)
            subtitle = [values?.localizedTypeDescription, size].compactMap { $0 }.joined(separator: " · ")
        } else {
            subtitle = "missing from attachments/"
        }
        super.init(textCell: "")
    }

    required init(coder: NSCoder) { fatalError() }

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
                            glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let full = MainActor.assumeIsolated { Settings.cardLayout } == "full"
        return NSRect(x: 0, y: cellBaselineOffset().y, width: full ? max(200, lineFrag.width - 2) : min(420, max(200, lineFrag.width - 2)), height: 64 + 12)
    }

    override func cellSize() -> NSSize { NSSize(width: 420, height: 76) }
    override func cellBaselineOffset() -> NSPoint {
        MainActor.assumeIsolated { Settings.inlineBaselineOffset(height: 76, fontSize: Settings.fontSize) }
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        view = controlView
        lastFrame = cellFrame
        let card = cellFrame.insetBy(dx: 0.5, dy: 6.5)
        let path = NSBezierPath(roundedRect: card, xRadius: 8, yRadius: 8)
        Theme.card.setFill()
        path.fill()
        Theme.cardBorder.setStroke()
        path.lineWidth = 1
        path.stroke()

        let iconRect = NSRect(x: card.minX + 12, y: card.midY - 20, width: 40, height: 40)
        if exists, !requested { requestThumbnail(scale: controlView?.window?.backingScaleFactor ?? 2) }
        let icon = thumbnail ?? (exists ? NSWorkspace.shared.icon(forFile: url.path)
                                 : NSImage(systemSymbolName: "questionmark.square.dashed", accessibilityDescription: nil))
        icon?.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: exists ? 1 : 0.5, respectFlipped: true, hints: nil)

        let textX = iconRect.maxX + 12
        let textW = card.maxX - textX - 12
        let title = NSAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: exists ? Theme.text : Theme.secondary,
        ])
        title.draw(with: NSRect(x: textX, y: card.midY - 18, width: textW, height: 18),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        NSAttributedString(string: subtitle, attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: Theme.secondary,
        ]).draw(with: NSRect(x: textX, y: card.midY + 2, width: textW, height: 16),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func requestThumbnail(scale: CGFloat) {
        requested = true
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 40, height: 40), scale: scale,
                                                   representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            guard let cg = rep?.cgImage else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.thumbnail = NSImage(cgImage: cg, size: NSSize(width: 40, height: 40))
                self.view?.setNeedsDisplay(self.lastFrame)
            }
        }
    }
}

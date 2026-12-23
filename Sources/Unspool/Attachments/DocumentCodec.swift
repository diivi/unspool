import AppKit
import UnspoolCore

/// An embedded file. In the text it's one U+FFFC character; on disk it's `![[name|width]]`.
final class UnspoolAttachment: NSTextAttachment {
    let name: String
    /// Display width in points from `|300`. nil = column width.
    var width: CGFloat?

    @MainActor
    init(name: String, width: CGFloat?, vault: Vault) {
        self.name = name
        self.width = width
        super.init(data: nil, ofType: nil)
        attachmentCell = AttachmentCells.cell(for: name, url: vault.attachmentURL(named: name), attachment: self)
    }

    required init?(coder: NSCoder) { fatalError() }

    var markdown: String {
        if let width { return "![[\(name)|\(Int(width))]]" }
        return "![[\(name)]]"
    }
}

/// Converts between the markdown body on disk and the attributed text in the editor.
@MainActor
enum DocumentCodec {
    static func attributed(fromMarkdown body: String, vault: Vault, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let out = NSMutableAttributedString(string: body, attributes: attributes)
        var swaps: [(NSRange, NSAttributedString)] = []
        let (galleries, inGallery) = galleryLines(in: body)
        for (range, names) in galleries {
            let g = NSMutableAttributedString(attachment: GalleryAttachment(names: names, vault: vault))
            g.addAttributes(attributes, range: NSRange(location: 0, length: g.length))
            swaps.append((range, g))
        }
        for link in LinkParser.links(in: body) where link.isEmbed && Vault.isAttachmentName(link.target) && !inGallery.contains(link.range.location) {
            swaps.append((link.range, attachmentString(name: link.target, width: width(from: link.alias), vault: vault, attributes: attributes)))
        }
        for (range, song) in Song.lines(in: body) {
            swaps.append((range, songString(song, attributes: attributes)))
        }
        for (range, place) in Place.lines(in: body) {
            swaps.append((range, placeString(place, attributes: attributes)))
        }
        for (range, web) in WebCard.lines(in: body) {
            swaps.append((range, webString(web, attributes: attributes)))
        }
        // From the end, so earlier ranges stay valid.
        for (range, replacement) in swaps.sorted(by: { $0.0.location > $1.0.location }) {
            out.replaceCharacters(in: range, with: replacement)
        }
        return out
    }

    /// Lines holding nothing but two or more picture embeds: each becomes one gallery. Returns the
    /// galleries (from the first embed to the last) and where the embeds in them start.
    static func galleryLines(in body: String) -> ([(NSRange, [String])], Set<Int>) {
        let ns = body as NSString
        var byLine: [Int: [WikiLink]] = [:]
        for link in LinkParser.links(in: body) where link.isEmbed && Vault.isAttachmentName(link.target) {
            byLine[ns.lineRange(for: NSRange(location: link.range.location, length: 0)).location, default: []].append(link)
        }
        var out: [(NSRange, [String])] = []
        var taken = Set<Int>()
        for (start, links) in byLine where links.count >= 2 {
            guard links.allSatisfy({ AttachmentCells.imageExtensions.contains(($0.target as NSString).pathExtension.lowercased()) }) else { continue }
            var line = ns.substring(with: ns.lineRange(for: NSRange(location: start, length: 0)))
            for l in links { line = line.replacingOccurrences(of: ns.substring(with: l.range), with: "") }
            guard line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let sorted = links.sorted { $0.range.location < $1.range.location }
            let range = NSRange(location: sorted[0].range.location, length: NSMaxRange(sorted.last!.range) - sorted[0].range.location)
            out.append((range, sorted.map(\.target)))
            taken.formUnion(sorted.map(\.range.location))
        }
        return (out, taken)
    }

    static func songString(_ song: Song, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let s = NSMutableAttributedString(attachment: SongAttachment(song: song))
        s.addAttributes(attributes, range: NSRange(location: 0, length: s.length))
        return s
    }

    static func placeString(_ place: Place, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let s = NSMutableAttributedString(attachment: PlaceAttachment(place: place))
        s.addAttributes(attributes, range: NSRange(location: 0, length: s.length))
        return s
    }

    static func webString(_ web: WebCard, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let s = NSMutableAttributedString(attachment: WebAttachment(web: web))
        s.addAttributes(attributes, range: NSRange(location: 0, length: s.length))
        return s
    }

    static func attachmentString(name: String, width: CGFloat?, vault: Vault,
                                 attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let a = UnspoolAttachment(name: name, width: width, vault: vault)
        let s = NSMutableAttributedString(attachment: a)
        s.addAttributes(attributes, range: NSRange(location: 0, length: s.length))
        return s
    }

    static func markdown(from s: NSAttributedString, range: NSRange? = nil) -> String {
        let r = range ?? NSRange(location: 0, length: s.length)
        guard r.length > 0 else { return "" }
        var out = ""
        s.enumerateAttribute(.attachment, in: r) { value, sub, _ in
            if let a = value as? UnspoolAttachment {
                out += String(repeating: a.markdown, count: sub.length)
            } else if let a = value as? GalleryAttachment {
                out += String(repeating: a.markdown, count: sub.length)
            } else if let a = value as? SongAttachment {
                out += String(repeating: a.markdown, count: sub.length)
            } else if let a = value as? PlaceAttachment {
                out += String(repeating: a.markdown, count: sub.length)
            } else if let a = value as? WebAttachment {
                out += String(repeating: a.markdown, count: sub.length)
            } else {
                out += (s.string as NSString).substring(with: sub).replacingOccurrences(of: "\u{FFFC}", with: "")
            }
        }
        return out
    }

    static func embeds(in s: NSAttributedString) -> Set<String> {
        var names = Set<String>()
        s.enumerateAttribute(.attachment, in: NSRange(location: 0, length: s.length)) { value, _, _ in
            if let a = value as? UnspoolAttachment { names.insert(a.name) }
            if let a = value as? GalleryAttachment { names.formUnion(a.names) }
        }
        return names
    }

    private static func width(from alias: String?) -> CGFloat? {
        guard let alias, let w = Double(alias.trimmingCharacters(in: .whitespaces).split(separator: "x").first ?? ""), w > 0 else { return nil }
        return CGFloat(w)
    }
}

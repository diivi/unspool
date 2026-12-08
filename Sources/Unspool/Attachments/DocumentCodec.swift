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
        for link in LinkParser.links(in: body) where link.isEmbed && Vault.isAttachmentName(link.target) {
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
        }
        return names
    }

    private static func width(from alias: String?) -> CGFloat? {
        guard let alias, let w = Double(alias.trimmingCharacters(in: .whitespaces).split(separator: "x").first ?? ""), w > 0 else { return nil }
        return CGFloat(w)
    }
}

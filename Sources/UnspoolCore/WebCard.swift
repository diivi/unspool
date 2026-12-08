import Foundation

/// A web page as a card: something watched or played in a browser, or a link pasted on its own line.
/// In a note it's one plain markdown line, readable in any app:
///
///     ▶️ [Video title — Channel](https://www.youtube.com/watch?v=…)
///     🔗 [Page title — site.com](https://site.com/page)
///
/// Unspool draws it as a card (the page's picture, title, gray subtitle). The picture and the site's
/// icon are only a cache, fetched again from the link when missing.
public struct WebCard: Sendable, Equatable {
    public enum Kind: String, Sendable {
        /// Watched or listened to (What's Playing).
        case watched = "▶️"
        /// A link pasted on its own line.
        case link = "🔗"
    }

    public let kind: Kind
    public let title: String
    /// The channel or artist for `watched`; the site for `link`. May be empty.
    public let subtitle: String
    public let url: URL

    public init(kind: Kind, title: String, subtitle: String, url: URL) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.url = url
    }

    /// "youtube.com" for https://www.youtube.com/….
    public static func site(of url: URL) -> String {
        var host = url.host ?? url.absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    public var isYouTube: Bool {
        let host = Self.site(of: url)
        return host == "youtube.com" || host == "youtu.be" || host == "m.youtube.com" || host == "music.youtube.com"
    }

    public var markdown: String {
        func clean(_ s: String) -> String {
            s.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: " — ", with: " - ")
        }
        let label = subtitle.isEmpty ? clean(title) : "\(clean(title)) — \(clean(subtitle))"
        return "\(kind.rawValue) [\(label)](\(url.absoluteString))"
    }

    /// File name for the cached picture (FNV-1a of the link).
    public var cacheKey: String {
        let hash = url.absoluteString.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        return "web-" + String(hash, radix: 16)
    }

    /// Groups: 1 the mark; 2 title and 3 subtitle, or 4 the title alone; 5 the link.
    nonisolated(unsafe) static let lineRegex = try! NSRegularExpression(
        pattern: #"(?:^|(?<=[ \t]))(▶️|🔗) \[(?:((?:(?!\]\()[^\n])+) — ([^\]\n]*)|((?:(?!\]\()[^\n])+?))\]\((https?://[^)\s]+)\)(?=[ \t]|$)"#, options: [.anchorsMatchLines])

    /// Cards in a markdown body: alone on a line, or among words (the inline layout), each with its range.
    public static func lines(in body: String) -> [(NSRange, WebCard)] {
        guard body.contains("▶️") || body.contains("🔗") else { return [] }
        let ns = body as NSString
        return lineRegex.matches(in: body, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let kind = Kind(rawValue: ns.substring(with: m.range(at: 1))) else { return nil }
            let split = m.range(at: 2).location != NSNotFound
            let title = ns.substring(with: m.range(at: split ? 2 : 4)).trimmingCharacters(in: .whitespaces)
            let subtitle = split ? ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces) : ""
            guard !title.isEmpty, let url = URL(string: ns.substring(with: m.range(at: 5))) else { return nil }
            return (m.range, WebCard(kind: kind, title: title, subtitle: subtitle, url: url))
        }
    }

    /// A single http(s) address and nothing else, as pasted.
    public static func loneURL(_ text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(where: \.isWhitespace),
              t.lowercased().hasPrefix("http://") || t.lowercased().hasPrefix("https://"),
              let url = URL(string: t), url.host?.contains(".") == true else { return nil }
        return url
    }

    /// A song's name and artist from the title a Spotify or Apple Music page gives:
    /// "Song - song and lyrics by Artist | Spotify", "Song by Artist on Apple Music".
    public static func songParts(fromPageTitle raw: String) -> (title: String, artist: String) {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" | Spotify", " on Apple Music", " on Apple Podcasts", " - Apple Music"] where t.hasSuffix(suffix) {
            t.removeLast(suffix.count)
        }
        for marker in [" - song and lyrics by ", " - song by ", " - Single by ", " - podcast episode by ", " by "] {
            if let r = t.range(of: marker, options: .backwards) {
                let title = String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                let artist = String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { return (title, artist) }
            }
        }
        return (t, "")
    }
}

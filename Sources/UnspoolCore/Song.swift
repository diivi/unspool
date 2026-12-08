import Foundation

/// A song or podcast episode, on Spotify or Apple Music / Podcasts.
/// In a note it's one plain markdown line, readable in any app:
///
///     🎵 [Title — Artist](https://open.spotify.com/track/…)
///     🎵 [Title — Artist](https://music.apple.com/us/song/…/123)
///
/// Unspool draws that line as a card (cover, bold title, gray artist).
public struct Song: Sendable, Equatable {
    public enum Service: String, Sendable { case spotify, apple }

    public let service: Service
    /// Spotify: "track", "episode", or "search" (the id is then the words searched for).
    /// Apple: "song" or "episode".
    public let kind: String
    public let id: String
    public let title: String
    /// Artists, or the podcast's name.
    public let artist: String
    /// Album art, when the source gave one. Otherwise it's found from the link (`CoverLookup`).
    public var cover: URL?
    /// Apple links keep their full form (country, name); Spotify's are rebuilt from the id.
    private var appleLink: URL?

    /// A Spotify track or episode.
    public init(id: String, kind: String, title: String, artist: String, cover: URL? = nil) {
        service = .spotify
        self.id = id
        self.kind = kind
        self.title = title
        self.artist = artist
        self.cover = cover
    }

    /// A song or episode on Apple Music / Podcasts, from its share link.
    public init?(appleLink: URL, title: String, artist: String, cover: URL? = nil) {
        guard let (kind, id) = Self.appleID(appleLink) else { return nil }
        service = .apple
        self.kind = kind
        self.id = id
        self.title = title
        self.artist = artist
        self.cover = cover
        self.appleLink = appleLink
    }

    /// A song heard on Spotify whose track isn't known (Spotify isn't connected on this device):
    /// the link searches Spotify for it.
    public static func spotifySearch(title: String, artist: String) -> Song {
        let words = [title, artist].filter { !$0.isEmpty }.joined(separator: " ")
        return Song(id: words, kind: "search", title: title, artist: artist)
    }

    private static let pathSafe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    public var link: URL {
        switch service {
        case .spotify where kind == "search":
            return URL(string: "https://open.spotify.com/search/" + (id.addingPercentEncoding(withAllowedCharacters: Self.pathSafe) ?? ""))!
        case .spotify: return URL(string: "https://open.spotify.com/\(kind)/\(id)")!
        case .apple: return appleLink!
        }
    }

    /// Opens the Spotify app directly ("spotify:track:…"). Apple's links open Music or Podcasts by themselves.
    public var appURL: URL? {
        guard service == .spotify else { return nil }
        let id = kind == "search" ? (self.id.addingPercentEncoding(withAllowedCharacters: Self.pathSafe) ?? "") : self.id
        return URL(string: "spotify:\(kind):\(id)")
    }

    /// File name for a cached cover. Spotify ids stay bare, as before Apple links existed.
    public var cacheKey: String {
        switch service {
        case .spotify where kind == "search":
            // Words can't be a file name; a stable hash of them can (FNV-1a).
            let hash = id.lowercased().utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
            return "spotify-search-" + String(hash, radix: 16)
        case .spotify: return id
        case .apple: return "apple-\(id)"
        }
    }

    public var markdown: String {
        func clean(_ s: String) -> String {
            s.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
                .replacingOccurrences(of: "\n", with: " ")
        }
        let label = artist.isEmpty ? clean(title) : "\(clean(title)) — \(clean(artist))"
        return "🎵 [\(label)](\(link.absoluteString))"
    }

    /// "🎵 [Title — Artist](link)", or "🎵 [Title](link)" when the artist isn't known.
    /// Groups: 1 title and 2 artist, or 3 the title alone; 4 the link.
    nonisolated(unsafe) static let lineRegex = try! NSRegularExpression(
        pattern: #"(?:^|(?<=[ \t]))🎵 \[(?:((?:(?!\]\()[^\n])+) — ([^\]\n]*)|((?:(?!\]\()[^\n])+?))\]\((https://[^)\s]+)\)(?=[ \t]|$)"#, options: [.anchorsMatchLines])

    /// Song lines in a markdown body, each with the range of the whole line (without its newline).
    public static func lines(in body: String) -> [(NSRange, Song)] {
        guard body.contains("🎵") else { return [] }
        let ns = body as NSString
        return lineRegex.matches(in: body, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let split = m.range(at: 1).location != NSNotFound
            let title = ns.substring(with: m.range(at: split ? 1 : 3)).trimmingCharacters(in: .whitespaces)
            let artist = split ? ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces) : ""
            guard !title.isEmpty, let url = URL(string: ns.substring(with: m.range(at: 4))),
                  let song = Song(link: url, title: title, artist: artist) else { return nil }
            return (m.range, song)
        }
    }

    /// From a Spotify or Apple link; nil for anything else.
    public init?(link: URL, title: String, artist: String) {
        if link.host == "open.spotify.com" {
            // /track/ID, also /intl-de/track/ID.
            let parts = link.pathComponents.filter { $0 != "/" && !$0.hasPrefix("intl-") }
            if parts.count >= 2, parts[0] == "search" {
                // pathComponents are already decoded: "Jerk It Out Caesars".
                self.init(id: parts[1...].joined(separator: "/"), kind: "search", title: title, artist: artist)
                return
            }
            guard parts.count >= 2, ["track", "episode"].contains(parts[0]),
                  parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            self.init(id: parts[1], kind: parts[0], title: title, artist: artist)
        } else {
            self.init(appleLink: link, title: title, artist: artist)
        }
    }

    /// music.apple.com/…/song/name/123, …/album/name/1?i=123, podcasts.apple.com/…/id1?i=123.
    private static func appleID(_ url: URL) -> (String, String)? {
        guard let host = url.host, host == "music.apple.com" || host == "podcasts.apple.com" else { return nil }
        let kind = host == "podcasts.apple.com" ? "episode" : "song"
        if let i = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "i" })?.value,
           !i.isEmpty, i.allSatisfy(\.isNumber) { return (kind, i) }
        var last = url.lastPathComponent
        if last.hasPrefix("id") { last.removeFirst(2) }
        guard url.path.contains("/song/"), !last.isEmpty, last.allSatisfy(\.isNumber) else { return nil }
        return (kind, last)
    }
}

/// Finds covers and links without signing in to anything.
public enum CoverLookup {
    /// Spotify: the oEmbed preview's thumbnail. Apple: the iTunes lookup's artwork at 600 px.
    public static func coverURL(for song: Song, session: URLSession = .shared) async -> URL? {
        if let cover = song.cover { return cover }
        // A Spotify search has no track to ask Spotify about: Apple has the same album art.
        if song.service == .spotify, song.kind == "search" {
            return await appleSong(title: song.title, artist: song.artist, session: session)?.cover
        }
        switch song.service {
        case .spotify:
            var c = URLComponents(string: "https://open.spotify.com/oembed")!
            c.queryItems = [URLQueryItem(name: "url", value: song.link.absoluteString)]
            guard let json = await fetchJSON(c.url!, session: session) else { return nil }
            return (json["thumbnail_url"] as? String).flatMap(URL.init(string:))
        case .apple:
            var c = URLComponents(string: "https://itunes.apple.com/lookup")!
            c.queryItems = [URLQueryItem(name: "id", value: song.id)]
            guard let json = await fetchJSON(c.url!, session: session),
                  let first = (json["results"] as? [[String: Any]])?.first else { return nil }
            return artwork(first)
        }
    }

    /// The song on Apple Music (or the episode on Apple Podcasts), searched by name. For songs that
    /// came from somewhere without a link, like a journaling suggestion.
    public static func appleSong(title: String, artist: String, podcast: Bool = false,
                                 session: URLSession = .shared) async -> Song? {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [
            URLQueryItem(name: "term", value: "\(title) \(artist)"),
            URLQueryItem(name: "entity", value: podcast ? "podcastEpisode" : "song"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        guard let json = await fetchJSON(c.url!, session: session),
              let results = json["results"] as? [[String: Any]], !results.isEmpty else { return nil }
        // Prefer an exact title match; otherwise the top result.
        let folded = TextSearch.fold(title)
        let pick = results.first { TextSearch.fold(($0["trackName"] as? String) ?? "") == folded } ?? results[0]
        guard let link = (pick["trackViewUrl"] as? String ?? pick["episodeUrl"] as? String).flatMap(URL.init(string:)) else { return nil }
        let cleaned = cleanAppleLink(link)
        // Apple's journaling suggestions sometimes leave the artist out: take it from the result.
        let found = (pick["artistName"] as? String ?? pick["collectionName"] as? String) ?? ""
        return Song(appleLink: cleaned, title: title, artist: artist.isEmpty ? found : artist, cover: artwork(pick))
    }

    private static func artwork(_ item: [String: Any]) -> URL? {
        guard let raw = item["artworkUrl600"] as? String ?? item["artworkUrl100"] as? String else { return nil }
        return URL(string: raw.replacingOccurrences(of: "100x100bb", with: "600x600bb"))
    }

    /// Drops tracking parameters ("uo=4"), keeps "i".
    private static func cleanAppleLink(_ url: URL) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        c.queryItems = c.queryItems?.filter { $0.name == "i" }
        if c.queryItems?.isEmpty == true { c.queryItems = nil }
        return c.url ?? url
    }

    private static func fetchJSON(_ url: URL, session: URLSession) async -> [String: Any]? {
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

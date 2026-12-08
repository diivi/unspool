import AppKit
import UnspoolCore

/// What's playing on this Mac, from any app: Spotify, Music, Podcasts, a YouTube video in a browser.
///
/// macOS (15.4 and later) only tells Apple's own programs what's playing, so Unspool asks through
/// /usr/bin/perl, which loads the small helper library bundled in Unspool.app (NowPlaying/now-playing.m)
/// and prints every player as JSON. No sign-in, nothing kept running.
@MainActor
enum NowPlaying {
    struct Player: Decodable {
        var bundleID: String?
        var app: String?
        var title: String?
        var artist: String?
        var album: String?
        var playing: Bool?
        /// The app macOS itself counts as now playing (what Control Center shows).
        var active: Bool?
        /// A file with the artwork macOS shows for it (Control Center's), when there is one.
        var artwork: String?

        enum CodingKeys: String, CodingKey { case bundleID, app, title, artist, album, playing, active, artwork }

        /// Lenient: one odd field (a 0 where true/false was expected) shouldn't lose every player.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func text(_ k: CodingKeys) -> String? { try? c.decodeIfPresent(String.self, forKey: k) }
            func flag(_ k: CodingKeys) -> Bool? {
                if let b = try? c.decodeIfPresent(Bool.self, forKey: k) { return b }
                if let n = try? c.decodeIfPresent(Double.self, forKey: k) { return n != 0 }
                return nil
            }
            bundleID = text(.bundleID); app = text(.app); title = text(.title); artist = text(.artist); album = text(.album)
            playing = flag(.playing); active = flag(.active); artwork = text(.artwork)
        }

        var hasTitle: Bool { !(title ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// What it becomes in a note.
    enum Result {
        case song(Song)
        case web(WebCard)
        /// A plain line, for apps that give no link (or no title, like Stremio).
        case text(String)
        case nothing
    }

    /// The player to use: one that's playing and says what; else one playing without a title;
    /// else the one macOS counts as current (Stremio says neither title nor state, but macOS knows
    /// it's the one in use); else anything paused that says what.
    static func current(_ done: @escaping @MainActor (Player?) -> Void) {
        players { list in
            let pick = list.first { $0.playing == true && $0.hasTitle }
                ?? list.first { $0.playing == true }
                ?? list.first { $0.active == true }
                ?? list.first { $0.hasTitle }
            done(pick)
        }
    }

    /// Scratch space for the helper's artwork files; each is copied into a card's cache when used.
    private static let artDir: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Unspool", isDirectory: true)
        .appendingPathComponent("now-playing", isDirectory: true)

    /// Every player macOS knows about, read in the background (about a tenth of a second).
    static func players(_ done: @escaping @MainActor ([Player]) -> Void) {
        guard let lib = Bundle.main.privateFrameworksURL?.appendingPathComponent("libUnspoolNowPlaying.dylib"),
              FileManager.default.fileExists(atPath: lib.path) else { done([]); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            task.arguments = ["-e", "use DynaLoader; DynaLoader::dl_load_file($ARGV[0], 0) or exit 1;", lib.path]
            var env = ProcessInfo.processInfo.environment
            env["UNSPOOL_NOW_PLAYING"] = "1"
            if let dir = artDir {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                env["UNSPOOL_NOW_PLAYING_ART_DIR"] = dir.path
            }
            task.environment = env
            let out = Pipe()
            task.standardOutput = out
            task.standardError = FileHandle.nullDevice
            var list: [Player] = []
            if (try? task.run()) != nil {
                // The helper gives up on its own after 3 s; this is only a backstop.
                let killer = DispatchWorkItem { if task.isRunning { task.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: killer)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                killer.cancel()
                list = (try? JSONDecoder().decode([Player].self, from: data)) ?? []
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(list) } }
        }
    }

    /// Turns what's playing into a card: Spotify and Music songs as song cards, a browser video as a
    /// card linking to its tab, anything else as a plain line.
    static func resolve(_ finish: @escaping @MainActor (Result) -> Void) {
        current { player in
            guard let player else { finish(.nothing); return }
            // Whatever the card becomes, its picture is the artwork macOS has, not a guess from the web.
            let done: @MainActor (Result) -> Void = { result in
                if let art = player.artwork {
                    let source = URL(fileURLWithPath: art)
                    switch result {
                    case .song(let song): CoverStore.shared.adopt(source, for: song)
                    case .web(let web): LinkPreviews.shared.adoptPicture(source, for: web)
                    default: break
                    }
                }
                finish(result)
            }
            let id = player.bundleID ?? ""
            let app = player.app ?? "an app"
            let title = (player.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = (player.artist ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { done(.text("▶️ Playing in \(app)")); return }
            let plain = "▶️ " + ([title, artist].filter { !$0.isEmpty }.joined(separator: " — ")) + " · " + app

            switch id {
            case "com.spotify.client":
                // The exact track (so the right link and cover), asked of the Spotify app itself.
                // Without Automation permission, a search link; its cover is then a best guess.
                Browsers.spotifyTrackID { id in
                    if let id {
                        done(.song(Song(id: id, kind: "track", title: title, artist: artist)))
                    } else {
                        done(.song(.spotifySearch(title: title, artist: artist)))
                    }
                }
            case "com.apple.Music", "com.apple.podcasts":
                let podcast = id == "com.apple.podcasts"
                Task {
                    let song = await CoverLookup.appleSong(title: title, artist: artist, podcast: podcast)
                    done(song.map(Result.song) ?? .text("🎵 " + [title, artist].filter { !$0.isEmpty }.joined(separator: " — ")))
                }
            default:
                guard Browsers.isBrowser(id) else { done(.text(plain)); return }
                Browsers.tabURL(bundleID: id, matching: title) { url in
                    if let url {
                        done(.web(WebCard(kind: .watched, title: title, subtitle: artist, url: url)))
                    } else {
                        done(.text(plain))
                    }
                }
            }
        }
    }
}

/// Asks a browser (with Automation permission, once) which tab is playing, by its title.
@MainActor
enum Browsers {
    private static let chromium: Set<String> = [
        "com.brave.Browser", "com.google.Chrome", "com.google.Chrome.beta", "com.microsoft.edgemac",
        "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "org.chromium.Chromium",
        "company.thebrowser.dia",
    ]
    private static let safari: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]

    static func isBrowser(_ id: String) -> Bool { chromium.contains(id) || safari.contains(id) }

    /// "spotify:track:ABC" → "ABC", from the Spotify app.
    static func spotifyTrackID(_ done: @escaping @MainActor (String?) -> Void) {
        let source = """
        tell application id "com.spotify.client" to return id of current track
        """
        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSDictionary?
            let raw = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue ?? ""
            let parts = raw.split(separator: ":")
            let id = parts.count == 3 && parts[1] == "track" ? String(parts[2]) : nil
            let clean = id.flatMap { $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } ? $0 : nil }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(clean) } }
        }
    }

    /// The first tab whose title contains `title` ("Video – YouTube" for "Video").
    static func tabURL(bundleID id: String, matching title: String, _ done: @escaping @MainActor (URL?) -> Void) {
        let needle = title.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let tabTitle = safari.contains(id) ? "name" : "title"
        let source = """
        tell application id "\(id)"
            repeat with w in windows
                repeat with t in tabs of w
                    if (\(tabTitle) of t) contains "\(needle)" then return URL of t
                end repeat
            end repeat
        end tell
        return ""
        """
        // NSAppleScript waits for the browser; off the main thread so typing never stalls.
        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue
            let url = result.flatMap { WebCard.loneURL($0) }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(url) } }
        }
    }
}

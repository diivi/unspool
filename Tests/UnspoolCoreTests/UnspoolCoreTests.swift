import Foundation
import Testing
@testable import UnspoolCore

@Suite struct FrontmatterTests {
    @Test func roundTripKeepsUnknownKeys() throws {
        let text = """
        ---
        created: 2026-12-04T09:15:22+05:30
        tags:
          - idea
        updated: 2026-12-04T10:00:00+05:30
        aliases: [x]
        ---
        Hello world
        """
        let (fm, body) = FrontmatterCodec.split(text)
        let front = try #require(fm)
        #expect(body == "Hello world")
        #expect(front.created == FrontmatterCodec.parseDate("2026-12-04T09:15:22+05:30"))
        #expect(front.otherLines == ["tags:", "  - idea", "aliases: [x]"])

        let joined = FrontmatterCodec.join(front, body: body)
        let (fm2, body2) = FrontmatterCodec.split(joined)
        #expect(fm2 == front)
        #expect(body2 == body)
    }

    @Test func noFrontmatter() {
        let (fm, body) = FrontmatterCodec.split("just text\n---\nmore")
        #expect(fm == nil)
        #expect(body == "just text\n---\nmore")
    }

    @Test func unclosedFrontmatterIsBody() {
        let (fm, body) = FrontmatterCodec.split("---\nnot closed")
        #expect(fm == nil)
        #expect(body == "---\nnot closed")
    }

    @Test func looseDates() {
        #expect(FrontmatterCodec.parseDate("2026-12-04") != nil)
        #expect(FrontmatterCodec.parseDate("\"2026-12-04 09:15\"") != nil)
        #expect(FrontmatterCodec.parseDate("nonsense") == nil)
    }

    @Test func formatHasOffset() {
        let s = FrontmatterCodec.format(Date(timeIntervalSince1970: 0), timeZone: TimeZone(secondsFromGMT: 19800)!)
        #expect(s == "1970-01-01T05:30:00+05:30")
    }
}

@Suite struct LinkTests {
    @Test func parsesLinksAliasesHeadingsEmbeds() {
        let links = LinkParser.links(in: "a [[Mom]] b [[Work Log|log]] c [[Ideas#Big]] ![[pic.png|300]] [[]]")
        #expect(links.map(\.target) == ["Mom", "Work Log", "Ideas", "pic.png"])
        #expect(links[1].alias == "log")
        #expect(links[2].heading == "Big")
        #expect(links[3].isEmbed && links[3].alias == "300")
    }

    @Test func rewriteKeepsAliasAndIsCaseInsensitive() {
        let (out, n) = LinkParser.rewrite("[[mom]] and [[Mom|her]] and [[Mom#x]] not [[Mommy]]", from: "Mom", to: "Mother")
        #expect(n == 3)
        #expect(out == "[[Mother]] and [[Mother|her]] and [[Mother#x]] not [[Mommy]]")
    }

    @Test func wordCounts() {
        #expect(TextStats.wordCount("hello  world\nagain") == 3)
        #expect(TextStats.bodyWordCount("# Title\n- one two\n![[pic.png]] three") == 4)
        #expect(TextStats.preview("\n\n# Heading\nbody") == "Heading")
        #expect(TextStats.preview("Read [this post](https://x.com/a_b) today") == "Read this post today")
    }
}

@Suite struct VaultTests {
    func tempVault() throws -> Vault {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("unspool-test-\(UUID().uuidString)")
        let v = Vault(root: dir)
        v.ensureDirectories()
        return v
    }

    @Test func sanitize() {
        #expect(Vault.sanitize("  a/b:c  ") == "a-b-c")
        #expect(Vault.sanitize("..hidden.md") == "hidden")
        #expect(Vault.sanitize("x [[y]] | z #t") == "x ((y)) - z t")
    }

    @Test func saveDropsSpacesAtTheEndOnly() throws {
        let v = try tempVault()
        let a = v.url(forName: "Trip", kind: .journal)
        try v.save(url: a, kind: .journal, body: "line one  \nbooked [[Packing List]] \t ", front: nil)
        #expect(try v.load(a).1 == "line one  \nbooked [[Packing List]]")
        #expect(Vault.trimmingTrailingSpaces("a\n") == "a\n")
        #expect(Vault.trimmingTrailingSpaces("   ") == "")
    }

    @Test func leadingHeadingNamesTheNote() {
        #expect(Vault.leadingHeading("# Lisbon trip\nbooked it") == "Lisbon trip")
        #expect(Vault.leadingHeading("\n\n  # Lisbon trip ##\n") == "Lisbon trip")
        #expect(Vault.leadingHeading("## Lisbon trip") == nil)
        #expect(Vault.leadingHeading("booked it\n# Lisbon trip") == nil)
        #expect(Vault.leadingHeading("#travel plans") == nil)
        #expect(Vault.leadingHeading("#  ") == nil)
        #expect(Vault.leadingHeading("") == nil)
    }

    @Test func saveScanRenameRewrite() throws {
        let v = try tempVault()
        let a = v.url(forName: "Alpha", kind: .journal)
        let mom = v.url(forName: "Mom", kind: .person)
        try v.save(url: mom, kind: .person, body: "calls on sundays", front: nil)
        try v.save(url: a, kind: .journal, body: "talked to [[Mom|mum]] and [[mom]]", front: nil)

        v.scan()
        #expect(v.entries.count == 2)
        #expect(v.backlinks(to: "Mom").map(\.name) == ["Alpha"])
        #expect(v.entry(named: "MOM")?.kind == .person)

        let (renamed, rewritten) = try v.rename(v.entry(named: "Mom")!, to: "Mother")
        #expect(renamed.name == "Mother")
        #expect(rewritten == [a])
        let (_, body) = try v.load(a)
        #expect(body == "talked to [[Mother|mum]] and [[Mother]]")
        #expect(v.backlinks(to: "Mother").count == 1)
    }

    @Test func renameCollision() throws {
        let v = try tempVault()
        try v.save(url: v.url(forName: "One", kind: .journal), kind: .journal, body: "1", front: nil)
        try v.save(url: v.url(forName: "Two", kind: .person), kind: .person, body: "2", front: nil)
        #expect(throws: VaultError.self) { try v.rename(v.entry(named: "One")!, to: "two") }
        #expect(v.uniqueName("One") == "One 2")
    }

    @Test func saveKeepsCreatedAndBumpsUpdated() throws {
        let v = try tempVault()
        let url = v.url(forName: "E", kind: .journal)
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let (_, front) = try v.save(url: url, kind: .journal, body: "x", front: nil, now: t0)
        let (meta, _) = try v.save(url: url, kind: .journal, body: "x y", front: front, now: t0.addingTimeInterval(60))
        #expect(meta.created == t0)
        #expect(meta.updated == t0.addingTimeInterval(60))
        #expect(meta.wordCount == 2)
    }

    @Test func unusedAttachments() throws {
        let v = try tempVault()
        let used = try v.writeAttachment(Data([1]), preferredName: "a.png")
        let unused = try v.writeAttachment(Data([2]), preferredName: "a.png")
        #expect(unused == "a 2.png")
        try v.save(url: v.url(forName: "E", kind: .journal), kind: .journal, body: "![[\(used)]]", front: nil)
        #expect(v.unusedAttachments().map(\.lastPathComponent) == ["a 2.png"])
    }
}

@Suite struct ActivityTests {
    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    func day(_ d: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(d) * 86_400 + 3600) }

    @Test func streakCountsBackFromTodayOrYesterday() {
        var log = ActivityLog()
        log.add(words: 10, on: day(10), calendar: cal)
        log.add(words: 10, on: day(11), calendar: cal)
        log.add(words: 10, on: day(12), calendar: cal)
        #expect(log.streak(today: day(12), calendar: cal) == 3)
        #expect(log.streak(today: day(13), calendar: cal) == 3)
        #expect(log.streak(today: day(14), calendar: cal) == 0)
    }

    @Test func ignoresNonPositive() {
        var log = ActivityLog()
        log.add(words: -5, on: day(1), calendar: cal)
        #expect(log.days.isEmpty)
    }

    @Test func levels() {
        #expect(ActivityLog.level(forWords: 0) == 0)
        #expect(ActivityLog.level(forWords: 1) == 1)
        #expect(ActivityLog.level(forWords: 750) == 4)
    }
}

@Suite struct TagTests {
    func names(_ s: String) -> [String] {
        let ns = s as NSString
        return TagParser.tags(in: ns, range: NSRange(location: 0, length: ns.length)).map(\.name)
    }

    @Test func parsingRules() {
        #expect(names("#idea at start, (#paren) and #work/drift.") == ["idea", "paren", "work/drift"])
        #expect(names("# Heading") == [])
        #expect(names("C# and [[Note#Part]] and x.com/#top and issue #12") == [])
        #expect(names("trailing #tag- and #nest/") == ["tag", "nest"])
        #expect(names("#café #日記") == ["café", "日記"])
    }

    @Test func bodySkipsCodeAndDedupes() {
        let body = "#Idea here\n`#notatag` and #idea again\n```\n#fenced\n```\n#Travel"
        #expect(TagParser.tags(inBody: body) == ["Idea", "Travel"])
    }

    @Test func countsNestAndRelatedRanks() throws {
        let v = try VaultTests().tempVault()
        let now = Date()
        _ = try v.save(url: v.root.appendingPathComponent("A.md"), kind: .journal, body: "#work/drift and [[Sam]]", front: nil, now: now)
        _ = try v.save(url: v.root.appendingPathComponent("B.md"), kind: .journal, body: "#work/drift too", front: nil, now: now)
        _ = try v.save(url: v.root.appendingPathComponent("C.md"), kind: .journal, body: "#work only, with [[Sam]]", front: nil, now: now)
        _ = try v.save(url: v.root.appendingPathComponent("D.md"), kind: .journal, body: "links [[A]] #work/drift", front: nil, now: now)
        _ = try v.save(url: v.root.appendingPathComponent("E.md"), kind: .journal, body: "nothing shared #home", front: nil, now: now)

        let counts = v.tagCounts()
        #expect(counts.map(\.key) == ["work", "work/drift", "home"])
        #expect(counts.map(\.count) == [4, 3, 1])
        #expect(counts[1].leaf == "drift" && counts[1].depth == 1)
        #expect(Set(v.entries(tagged: "WORK").map(\.name)) == ["A", "B", "C", "D"])

        let a = try #require(v.entry(named: "A"))
        let related = v.related(to: a)
        // D links to A (already in "Linked from"), E shares nothing.
        #expect(related.map(\.meta.name) == ["B", "C"])
        #expect(related[0].reasons == ["#work/drift"])
        #expect(related[1].reasons == ["#work", "sam"])
    }
}

@Suite struct SearchTests {
    func m(_ text: String, _ query: String) -> Bool { TextSearch.matches(Data(text.utf8), words: TextSearch.words(query)) }

    @Test func wordsAnyOrderCaseAndAccents() {
        let note = "---\ncreated: 2026-12-04T09:00:00+05:30\n---\nTalked to Samuel at the Café about the TRIP."
        #expect(m(note, "trip samuel"))
        #expect(m(note, "cafe"))
        #expect(m(note, "CAFÉ"))
        #expect(!m(note, "trip priya"))
        #expect(!m(note, "created"))  // frontmatter isn't searched
        #expect(m("no frontmatter here", "FRONTMATTER"))
        #expect(m("日記を書いた", "日記"))
    }
}

@Suite struct WordListTests {
    @Test func binarySearchFindsEveryWordAndNothingElse() throws {
        let words = ["a", "an", "and", "because", "café", "don't", "the", "zebra"].sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
        let list = WordList(sortedLines: Data((words.joined(separator: "\n") + "\n").utf8))
        for w in words { #expect(list.contains(w), "\(w)") }
        for w in ["", "b", "becaus", "becausee", "teh", "zz", "aa", "Café"] { #expect(!list.contains(w), "\(w)") }
    }

    @Test func bundledListIsSortedForSearch() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/common-words.txt")
        let list = try #require(WordList(contentsOf: url))
        for w in ["the", "because", "definitely", "restaurant", "colour", "color", "don't", "i'm", "monday"] { #expect(list.contains(w), "\(w)") }
        for w in ["teh", "becuase", "definately"] { #expect(!list.contains(w), "\(w)") }
    }

    @Test func typoDistance() {
        #expect(Typo.distance("becuase", "because") == 1)
        #expect(Typo.distance("teh", "the") == 1)
        #expect(Typo.distance("definately", "definitely") == 1)
        #expect(Typo.distance("recieve", "receive") == 1)
        #expect(Typo.distance("chandreyee", "chandler") > 2)
    }
}

@Suite struct DeviceActivityTests {
    func tempVault() -> Vault {
        let v = Vault(root: FileManager.default.temporaryDirectory.appendingPathComponent("unspool-act-\(UUID().uuidString)"))
        v.ensureDirectories()
        return v
    }

    @Test func devicesAddUpWithoutOverwriting() throws {
        let v = tempVault()
        try v.save(url: v.url(forName: "A", kind: .journal), kind: .journal, body: "one two three", front: nil)
        v.scan()
        let mac = ActivityStore(vault: v)  // first open: backfilled from the entry
        #expect(mac.log.days.values.reduce(0, +) == 3)
        let phone = ActivityStore(vault: v, device: "ios-1")  // a log exists: no second backfill
        #expect(phone.log.days.values.reduce(0, +) == 3)
        phone.add(words: 10)
        mac.add(words: 5)
        #expect(mac.reloadOthers())
        #expect(mac.log.days.values.reduce(0, +) == 18)
        #expect(phone.reloadOthers())
        #expect(phone.log.days.values.reduce(0, +) == 18)
        #expect(!phone.reloadOthers())
    }

    @Test func undownloadedLogCountsAsExisting() throws {
        let v = tempVault()
        try FileManager.default.createDirectory(at: v.appDataDir, withIntermediateDirectories: true)
        try Data().write(to: v.appDataDir.appendingPathComponent(".activity.json.icloud"))
        try v.save(url: v.url(forName: "A", kind: .journal), kind: .journal, body: "words here", front: nil)
        v.scan()
        let phone = ActivityStore(vault: v, device: "ios-1")
        #expect(phone.log.days.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: phone.url.path))
    }
}

@Suite struct SongTests {
    @Test func spotifyAndAppleLines() {
        let body = """
        hi
        🎵 [the ride- — Lil Yachty](https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT)
        🎵 [Song [x] — Band](https://music.apple.com/us/album/name/1440?i=1441)
        🎵 [Ep — Show](https://podcasts.apple.com/us/podcast/show/id123?i=1000456)
        🎵 [Nope — X](https://example.com/track/1)
        """
        let songs = Song.lines(in: body).map(\.1)
        #expect(songs.count == 3)
        #expect(songs[0].service == .spotify && songs[0].id == "4cOdK2wGLETKBW3PvgPWqT" && songs[0].kind == "track")
        #expect(songs[0].appURL?.absoluteString == "spotify:track:4cOdK2wGLETKBW3PvgPWqT")
        #expect(songs[1].service == .apple && songs[1].id == "1441" && songs[1].kind == "song")
        #expect(songs[1].cacheKey == "apple-1441")
        #expect(songs[2].kind == "episode" && songs[2].id == "1000456")
        // Round trip: the markdown parses back to the same song.
        for s in songs { #expect(Song.lines(in: s.markdown).first?.1.link == s.link) }
        #expect(Song(id: "a", kind: "track", title: "T [1]", artist: "A").markdown == "🎵 [T (1) — A](https://open.spotify.com/track/a)")
    }

    @Test func songWithoutArtist() {
        let body = "🎵 [High And Low — ](https://music.apple.com/us/album/high-and-low/1440889952?i=1440890081)\n🎵 [Just a Title](https://open.spotify.com/track/abc)"
        let songs = Song.lines(in: body).map(\.1)
        #expect(songs.count == 2)
        #expect(songs[0].title == "High And Low" && songs[0].artist == "" && songs[0].id == "1440890081")
        #expect(songs[1].title == "Just a Title" && songs[1].artist == "")
        #expect(songs[1].markdown == "🎵 [Just a Title](https://open.spotify.com/track/abc)")
        #expect(Song.lines(in: "🎵 [A — B — C](https://open.spotify.com/track/x)").first?.1.artist == "C")
    }

    @Test func spotifySearch() {
        let s = Song.spotifySearch(title: "Jerk It Out", artist: "Caesars")
        #expect(s.link.absoluteString == "https://open.spotify.com/search/Jerk%20It%20Out%20Caesars")
        #expect(s.appURL?.absoluteString == "spotify:search:Jerk%20It%20Out%20Caesars")
        #expect(s.cacheKey.hasPrefix("spotify-search-") && !s.cacheKey.contains(" "))
        let back = Song.lines(in: s.markdown).first?.1
        #expect(back?.kind == "search" && back?.id == "Jerk It Out Caesars" && back?.link == s.link && back?.cacheKey == s.cacheKey)
        #expect(back?.title == "Jerk It Out" && back?.artist == "Caesars")
    }

    @Test func appleSongLinkWithoutAlbum() {
        let s = Song(link: URL(string: "https://music.apple.com/us/song/the-ride/1754")!, title: "t", artist: "a")
        #expect(s?.id == "1754")
        #expect(Song(link: URL(string: "https://music.apple.com/us/album/x/12")!, title: "t", artist: "a") == nil)
    }
}

@Suite struct PlaceTests {
    @Test func roundTrip() {
        let p = Place(name: "Blue Tokai (Indiranagar), Bengaluru", latitude: 12.97164, longitude: 77.5946)
        #expect(p.title == "Blue Tokai (Indiranagar)" && p.subtitle == "Bengaluru")
        #expect(!p.link.absoluteString.contains("(") && !p.link.absoluteString.contains(" "))
        let parsed = Place.lines(in: "hi\n" + p.markdown + "\nbye")
        #expect(parsed.count == 1)
        #expect(parsed[0].1 == p)
        #expect(Place.lines(in: "📍 Somewhere, no link").isEmpty)
        #expect(Place.lines(in: "📍 [X](https://maps.apple.com/place?coordinate=1.5,2.25&name=X)").first?.1.longitude == 2.25)
    }

    @Test func labelDropsRepeats() {
        #expect(Place.label(["Kanakapura Sangam Road, Kanakapura, Ramanagara", "Ramanagara"]) == "Kanakapura Sangam Road, Kanakapura, Ramanagara")
        #expect(Place.label(["Blue Tokai", nil, "Bengaluru"]) == "Blue Tokai, Bengaluru")
        #expect(Place.label(["Home", "home"]) == "Home")
    }
}

@Suite struct MoodQueueTests {
    @Test func roundTrip() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("moods-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let early = PendingMood(date: Date(timeIntervalSince1970: 1_000), valence: 0.33)
        let late = PendingMood(date: Date(timeIntervalSince1970: 2_000), valence: -1)
        try MoodQueue.add(late, in: folder)
        try MoodQueue.add(early, in: folder)
        let pending = MoodQueue.pending(in: folder)
        #expect(pending.map(\.mood) == [early, late])
        try FileManager.default.removeItem(at: pending[0].file)
        #expect(MoodQueue.pending(in: folder).map(\.mood) == [late])
        #expect(MoodScale.tag("Slightly Pleasant") == "#mood/slightly-pleasant")
    }
}

@Suite struct DefaultNameTests {
    @Test func recognisesAutomaticNames() {
        #expect(Vault.isDefaultName("2026-12-04 13.34"))
        #expect(Vault.isDefaultName("2026-12-04 13.34 2"))
        #expect(!Vault.isDefaultName("Tiles"))
        #expect(!Vault.isDefaultName("2026-12-04 13.34 notes"))
        #expect(Vault.isDefaultName(Vault.defaultEntryName(Date(timeIntervalSince1970: 1_800_000_000))))
    }
}

@Suite struct SnippetPlainTests {
    @Test func markdownReadsAsText() {
        #expect(TextSearch.plain("booked [[Lisbon Trip]] with [[Maya Iyer|Maya]]") == "booked Lisbon Trip with Maya")
        #expect(TextSearch.plain("📍 [Time Out Market, Lisbon](https://maps.apple.com/?ll=38.7,-9.1&q=Time%20Out)") == "📍 Time Out Market, Lisbon")
        #expect(TextSearch.plain("## A **bold** day") == "A bold day")
        #expect(TextSearch.plain("- [ ] the good shoes") == "the good shoes")
        #expect(TextSearch.plain("#travel/lisbon and #food") == "#travel/lisbon and #food")
    }
}

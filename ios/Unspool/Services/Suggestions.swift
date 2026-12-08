#if canImport(JournalingSuggestions)
import UnspoolCore
import Foundation
import HealthKit
import JournalingSuggestions
import UIKit

/// Turns a moment picked in Apple's journaling suggestions into lines of the entry:
/// photos and videos into attachments, songs and podcasts into cards, a workout, a place,
/// steps, people as [[links]], a mood as #mood tags, a reflection prompt as a quote.
@MainActor
enum SuggestionWriter {
    static func markdown(for suggestion: JournalingSuggestion, saveFile: (URL, String) -> String?) async -> String {
        var lines: [String] = []
        func add(_ s: String?) { if let s, !s.isEmpty, !lines.contains(s) { lines.append(s) } }

        for item in suggestion.items {
            if item.hasContent(ofType: JournalingSuggestion.Reflection.self),
               let r = try? await item.content(forType: JournalingSuggestion.Reflection.self) {
                add("> " + r.prompt)
            } else if item.hasContent(ofType: JournalingSuggestion.LivePhoto.self),
                      let p = try? await item.content(forType: JournalingSuggestion.LivePhoto.self) {
                add(saveFile(p.image, "Photo").map { "![[\($0)]]" })
            } else if item.hasContent(ofType: JournalingSuggestion.Photo.self),
                      let p = try? await item.content(forType: JournalingSuggestion.Photo.self) {
                add(saveFile(p.photo, "Photo").map { "![[\($0)]]" })
            } else if item.hasContent(ofType: JournalingSuggestion.Video.self),
                      let v = try? await item.content(forType: JournalingSuggestion.Video.self) {
                add(saveFile(v.url, "Video").map { "![[\($0)]]" })
            } else if item.hasContent(ofType: JournalingSuggestion.Song.self),
                      let s = try? await item.content(forType: JournalingSuggestion.Song.self) {
                // Apple Music's own songs come as Song (with the cover); other apps' as GenericMedia.
                add(await apple(title: s.song, artist: s.artist, artwork: s.artwork, podcast: false))
            } else if item.hasContent(ofType: JournalingSuggestion.Podcast.self),
                      let p = try? await item.content(forType: JournalingSuggestion.Podcast.self) {
                add(await apple(title: p.episode, artist: p.show, artwork: p.artwork, podcast: true))
            } else if item.hasContent(ofType: JournalingSuggestion.GenericMedia.self),
                      let m = try? await item.content(forType: JournalingSuggestion.GenericMedia.self) {
                add(await otherApp(title: m.title, artist: m.artist, icon: m.appIcon))
            } else if item.hasContent(ofType: JournalingSuggestion.WorkoutGroup.self),
                      let g = try? await item.content(forType: JournalingSuggestion.WorkoutGroup.self) {
                for w in g.workouts { add(workout(w)) }
            } else if item.hasContent(ofType: JournalingSuggestion.Workout.self),
                      let w = try? await item.content(forType: JournalingSuggestion.Workout.self) {
                add(workout(w))
            } else if item.hasContent(ofType: JournalingSuggestion.LocationGroup.self),
                      let g = try? await item.content(forType: JournalingSuggestion.LocationGroup.self) {
                for l in g.locations { add(place(l)) }
            } else if item.hasContent(ofType: JournalingSuggestion.Location.self),
                      let l = try? await item.content(forType: JournalingSuggestion.Location.self) {
                add(place(l))
            } else if item.hasContent(ofType: JournalingSuggestion.Contact.self),
                      let c = try? await item.content(forType: JournalingSuggestion.Contact.self) {
                add("[[\(Vault.sanitize(c.name))]]")
            } else if item.hasContent(ofType: JournalingSuggestion.MotionActivity.self),
                      let m = try? await item.content(forType: JournalingSuggestion.MotionActivity.self) {
                if m.steps > 0 { add("👣 \(m.steps.formatted()) steps") }
            } else if item.hasContent(ofType: JournalingSuggestion.StateOfMind.self),
                      let s = try? await item.content(forType: JournalingSuggestion.StateOfMind.self) {
                add(Health.tags(valence: s.state.valence, labels: s.state.labels))
            } else if item.hasContent(ofType: JournalingSuggestion.EventPoster.self),
                      let e = try? await item.content(forType: JournalingSuggestion.EventPoster.self) {
                add("📅 " + ([String(e.title.characters), e.placeName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")))
            }
        }
        // People and places sit on one line each, not one per row.
        return lines.joined(separator: "\n")
    }

    /// Played in Apple Music or Podcasts: a card with the Apple link, and the cover Apple gave.
    private static func apple(title: String?, artist: String?, artwork: URL?, podcast: Bool) async -> String? {
        guard let title, !title.isEmpty else { return nil }
        let artist = artist ?? ""
        guard let song = await CoverLookup.appleSong(title: title, artist: artist, podcast: podcast) else {
            return "🎵 " + (artist.isEmpty ? title : "\(title) — \(artist)")
        }
        if let artwork, let data = try? Data(contentsOf: artwork) { CoverStore.shared.store(data, for: song) }
        return song.markdown
    }

    /// Played in another app. Apple says which only by the app's icon, so Spotify is told apart by
    /// its green (and the icon is kept for Spotify cards). Apple doesn't give the track, so a
    /// Spotify song links to a Spotify search for it.
    private static func otherApp(title: String?, artist: String?, icon: URL?) async -> String? {
        guard let title, !title.isEmpty else { return nil }
        let artist = artist ?? ""
        let installed = UIApplication.shared.canOpenURL(URL(string: "spotify:")!)
        let spotify = icon.flatMap(AppIcons.looksLikeSpotify) ?? installed
        guard spotify else { return await apple(title: title, artist: artist, artwork: nil, podcast: false) }
        if let icon { AppIcons.keep(icon, as: "spotify") }
        return Song.spotifySearch(title: title, artist: artist).markdown
    }

    private static func workout(_ w: JournalingSuggestion.Workout) -> String? {
        guard let d = w.details else { return nil }
        var parts = [d.localizedName ?? "Workout"]
        if let km = d.distance?.doubleValue(for: .meterUnit(with: .kilo)), km > 0.05 {
            parts.append(km.formatted(.number.precision(.fractionLength(1))) + " km")
        }
        if let interval = d.date {
            parts.append(Duration.seconds(interval.duration).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
        }
        if let kcal = d.activeEnergyBurned?.doubleValue(for: .kilocalorie()), kcal > 0 { parts.append("\(Int(kcal)) kcal") }
        if let bpm = d.averageHeartRate?.doubleValue(for: HKUnit.count().unitDivided(by: .minute())), bpm > 0 { parts.append("\(Int(bpm)) bpm") }
        return "🏃 " + parts.joined(separator: " · ")
    }

    /// A map tile when the suggestion knows where it was; otherwise just the name.
    private static func place(_ l: JournalingSuggestion.Location) -> String? {
        let name = Place.label([l.place, l.city])
        guard !name.isEmpty else { return nil }
        guard let c = l.location?.coordinate else { return "📍 " + name }
        return Place(name: name, latitude: c.latitude, longitude: c.longitude).markdown
    }
}
#endif

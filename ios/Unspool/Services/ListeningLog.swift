import Foundation

/// What you played on Spotify, from the log Unspool on the Mac keeps in <folder>/.unspool/listening.json.
/// Only the Mac signs in to Spotify; the iPhone just reads the log (for Memories).
@MainActor
enum ListeningLog {
    struct Play: Codable {
        let at: Date
        let title: String
        let artist: String
        /// The Spotify track id (plays logged before it was recorded have none).
        var id: String?
    }

    static func plays(in interval: DateInterval) -> [Play] {
        guard let url = Store.shared.vault?.appDataDir.appendingPathComponent("listening.json"),
              let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let all = (try? decoder.decode([Play].self, from: data)) ?? []
        // One per play: older logs hold the same play more than once.
        var seen = Set<String>()
        return all.filter { interval.contains($0.at) && seen.insert("\(Int($0.at.timeIntervalSince1970))|\($0.title)").inserted }
            .sorted { $0.at < $1.at }
    }
}

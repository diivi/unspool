import Foundation

/// Five moods, shared by the Mac's Mood menus and the iPhone's Mood sheet (Health takes any
/// valence from -1 to 1, so five steps map onto it directly).
public enum MoodScale {
    public static let steps: [(name: String, valence: Double)] = [
        ("Very Unpleasant", -1), ("Unpleasant", -0.5), ("Neutral", 0), ("Pleasant", 0.5), ("Very Pleasant", 1),
    ]

    /// The old in-between steps: still read from older notes (they count halfway), never offered.
    public static let legacySteps: [(name: String, valence: Double)] = [
        ("Slightly Unpleasant", -0.25), ("Slightly Pleasant", 0.25),
    ]

    /// "Very Pleasant" → "#mood/very-pleasant".
    public static func tag(_ name: String) -> String {
        "#mood/" + name.lowercased().replacingOccurrences(of: " ", with: "-")
    }
}

/// A mood picked on the Mac, waiting for an iPhone to put it in Health (a Mac can't write to Health).
public struct PendingMood: Codable, Sendable, Equatable {
    public var id: UUID
    public var date: Date
    /// Health's scale: -1 (very unpleasant) to 1 (very pleasant).
    public var valence: Double

    public init(id: UUID = UUID(), date: Date = Date(), valence: Double) {
        self.id = id
        self.date = date
        self.valence = valence
    }
}

/// `.unspool/moods/`: one small file per waiting mood. The Mac only adds files and the iPhone only
/// removes them, so iCloud never has two versions of one file to reconcile.
public enum MoodQueue {
    public static func folder(in vault: Vault) -> URL {
        vault.appDataDir.appendingPathComponent("moods", isDirectory: true)
    }

    public static func add(_ mood: PendingMood, in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(mood).write(to: folder.appendingPathComponent("\(mood.id.uuidString).json"), options: .atomic)
    }

    /// The waiting moods, oldest first, with their files. Files iCloud hasn't brought down yet
    /// are asked for, and show up on a later call.
    public static func pending(in folder: URL) -> [(mood: PendingMood, file: URL)] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var out: [(PendingMood, URL)] = []
        for name in names {
            if name.hasPrefix("."), name.hasSuffix(".json.icloud") {
                let real = folder.appendingPathComponent(String(name.dropFirst().dropLast(".icloud".count)))
                try? FileManager.default.startDownloadingUbiquitousItem(at: real)
                continue
            }
            guard name.hasSuffix(".json") else { continue }
            let file = folder.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: file), let mood = try? decoder.decode(PendingMood.self, from: data) else { continue }
            out.append((mood, file))
        }
        return out.sorted { $0.0.date < $1.0.date }
    }
}

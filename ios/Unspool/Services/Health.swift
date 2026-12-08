import UnspoolCore
import HealthKit

/// Moods (Apple Health's State of Mind). In a note a mood is #mood tags, the way it's tracked on
/// the Mac; on iPhone it can also go to Health, and the day's logged moods show in Memories.
@MainActor
enum Health {
    static let store = HKHealthStore()
    static var available: Bool { HKHealthStore.isHealthDataAvailable() }

    static var saveMoods: Bool {
        get { UserDefaults.standard.object(forKey: "saveMoodsToHealth") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "saveMoodsToHealth") }
    }

    /// Seven steps, like the Health app's scale (shared with the Mac's Mood menu).
    static let valences: [(String, Double)] = MoodScale.steps.map { ($0.name, $0.valence) }

    static let pleasantLabels: [HKStateOfMind.Label] = [
        .happy, .calm, .content, .grateful, .joyful, .excited, .hopeful, .proud, .relieved, .confident,
        .peaceful, .satisfied, .passionate, .amused, .brave, .indifferent,
    ]
    static let unpleasantLabels: [HKStateOfMind.Label] = [
        .stressed, .anxious, .sad, .worried, .frustrated, .overwhelmed, .lonely, .irritated,
        .angry, .disappointed, .discouraged, .drained, .ashamed, .guilty, .scared, .annoyed, .jealous, .hopeless, .embarrassed, .disgusted,
    ]

    static func name(_ label: HKStateOfMind.Label) -> String {
        switch label {
        case .amazed: "amazed"; case .amused: "amused"; case .angry: "angry"; case .anxious: "anxious"
        case .ashamed: "ashamed"; case .brave: "brave"; case .calm: "calm"; case .content: "content"
        case .disappointed: "disappointed"; case .discouraged: "discouraged"; case .disgusted: "disgusted"
        case .embarrassed: "embarrassed"; case .excited: "excited"; case .frustrated: "frustrated"
        case .grateful: "grateful"; case .guilty: "guilty"; case .happy: "happy"; case .hopeless: "hopeless"
        case .irritated: "irritated"; case .jealous: "jealous"; case .joyful: "joyful"; case .lonely: "lonely"
        case .passionate: "passionate"; case .peaceful: "peaceful"; case .proud: "proud"; case .relieved: "relieved"
        case .sad: "sad"; case .scared: "scared"; case .stressed: "stressed"; case .surprised: "surprised"
        case .worried: "worried"; case .annoyed: "annoyed"; case .confident: "confident"; case .drained: "drained"
        case .hopeful: "hopeful"; case .indifferent: "indifferent"; case .overwhelmed: "overwhelmed"
        case .satisfied: "satisfied"
        @unknown default: "other"
        }
    }

    static func valenceName(_ v: Double) -> String {
        valences.min { abs($0.1 - v) < abs($1.1 - v) }!.0
    }

    /// "#mood/pleasant #mood/happy #mood/calm".
    static func tags(valence: Double, labels: [HKStateOfMind.Label]) -> String {
        let main = valenceName(valence).lowercased().replacingOccurrences(of: " ", with: "-")
        return (["#mood/" + main] + labels.map { "#mood/" + name($0) }).joined(separator: " ")
    }

    /// Marks moods that came from the Mac, so each goes into Health only once (from any device).
    static let moodIDKey = "UnspoolMoodID"

    static func save(valence: Double, labels: [HKStateOfMind.Label], at date: Date = Date(), id: UUID? = nil) async -> Bool {
        guard available else { return false }
        let type = HKObjectType.stateOfMindType()
        do {
            try await store.requestAuthorization(toShare: [type], read: [type])
            let sample = HKStateOfMind(date: date, kind: .momentaryEmotion, valence: valence, labels: labels, associations: [],
                                       metadata: id.map { [moodIDKey: $0.uuidString] })
            try await store.save(sample)
            return true
        } catch {
            return false
        }
    }

    /// Whether a mood from the Mac is in Health already (another iPhone or iPad may have sent it).
    static func hasMood(id: UUID) async -> Bool {
        guard available else { return false }
        let predicate = HKQuery.predicateForObjects(withMetadataKey: moodIDKey, allowedValues: [id.uuidString])
        let query = HKSampleQueryDescriptor(predicates: [.stateOfMind(predicate)], sortDescriptors: [], limit: 1)
        return ((try? await query.result(for: store)) ?? []).isEmpty == false
    }

    /// Moods picked on the Mac go into Health here, at the time they were picked, then their
    /// files are removed. Runs when Unspool opens or comes back; off with "Also save to Apple Health".
    static func sendMacMoods(vault: Vault) async {
        guard available, saveMoods, !sending else { return }
        sending = true
        defer { sending = false }
        for (mood, file) in MoodQueue.pending(in: MoodQueue.folder(in: vault)) {
            if await hasMood(id: mood.id) {
                try? FileManager.default.removeItem(at: file)
            } else if await save(valence: mood.valence, labels: [], at: mood.date, id: mood.id) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private static var sending = false

    /// Moods logged in Health that day (by any app), oldest first.
    static func moods(in interval: DateInterval) async -> [HKStateOfMind] {
        guard available else { return [] }
        let type = HKObjectType.stateOfMindType()
        try? await store.requestAuthorization(toShare: [], read: [type])
        let predicate = HKQuery.predicateForSamples(withStart: interval.start, end: interval.end)
        let query = HKSampleQueryDescriptor(predicates: [.stateOfMind(predicate)], sortDescriptors: [SortDescriptor(\.startDate)])
        return (try? await query.result(for: store)) ?? []
    }
}

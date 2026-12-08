import AVFoundation
import CoreLocation
import UnspoolCore
import EventKit
import HealthKit
import LocalAuthentication
import Observation
import Photos
import UIKit
import UniformTypeIdentifiers

/// What happened on an entry's day: photos and the places they were taken, calendar events,
/// Spotify plays, and moods logged in Health. Asked for only when Memories opens.
@MainActor @Observable
final class DayMemories {
    struct Event: Identifiable { let id: String; let title: String; let time: String }
    struct Spot: Identifiable { var id: String { place.name }; let place: Place }

    let day: Date
    private(set) var photos: [PHAsset] = []
    private(set) var places: [Spot] = []
    private(set) var events: [Event] = []
    private(set) var plays: [ListeningLog.Play] = []
    private(set) var moods: [HKStateOfMind] = []
    private(set) var loading = true
    private(set) var photosDenied = false
    private(set) var calendarDenied = false

    init(day: Date) { self.day = Calendar.current.startOfDay(for: day) }

    var interval: DateInterval { DateInterval(start: day, end: Calendar.current.date(byAdding: .day, value: 1, to: day)!) }

    func load() async {
        loading = true
        async let p: Void = loadPhotos()
        async let e: Void = loadEvents()
        async let m: [HKStateOfMind] = Health.moods(in: interval)
        plays = ListeningLog.plays(in: interval)
        _ = await (p, e)
        moods = await m
        loading = false
    }

    private func loadPhotos() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { photosDenied = true; return }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@", interval.start as NSDate, interval.end as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let result = PHAsset.fetchAssets(with: options)
        var assets: [PHAsset] = []
        result.enumerateObjects { a, _, _ in if a.mediaType == .image || a.mediaType == .video { assets.append(a) } }
        photos = assets
        // Places: one per spot (photos within ~300 m are the same place).
        var spots: [CLLocation] = []
        for a in assets {
            guard let loc = a.location, !spots.contains(where: { $0.distance(from: loc) < 300 }) else { continue }
            spots.append(loc)
        }
        var named: [Spot] = []
        for spot in spots.prefix(8) {
            if let place = await Places.place(at: spot), !named.contains(where: { $0.id == place.name }) {
                named.append(Spot(place: place))
            }
        }
        places = named
    }

    private func loadEvents() async {
        let store = EKEventStore()
        guard (try? await store.requestFullAccessToEvents()) == true else { calendarDenied = true; return }
        let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: nil)
        events = store.events(matching: predicate).sorted { $0.startDate < $1.startDate }.map { e in
            let time = e.isAllDay ? "All day" : e.startDate.formatted(date: .omitted, time: .shortened)
            return Event(id: e.eventIdentifier ?? UUID().uuidString, title: e.title ?? "Event", time: time)
        }
    }

    /// The photo's original data (HEIC or JPEG), for attachments/.
    static func data(for asset: PHAsset) async -> (Data, String)? {
        if asset.mediaType == .video {
            return await withCheckedContinuation { c in
                let o = PHVideoRequestOptions()
                o.isNetworkAccessAllowed = true
                o.deliveryMode = .mediumQualityFormat
                PHImageManager.default().requestAVAsset(forVideo: asset, options: o) { av, _, _ in
                    guard let url = (av as? AVURLAsset)?.url, let data = try? Data(contentsOf: url) else { c.resume(returning: nil); return }
                    c.resume(returning: (data, url.pathExtension.lowercased().isEmpty ? "mov" : url.pathExtension.lowercased()))
                }
            }
        }
        return await withCheckedContinuation { c in
            let o = PHImageRequestOptions()
            o.isNetworkAccessAllowed = true
            o.deliveryMode = .highQualityFormat
            o.version = .current
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: o) { data, uti, _, _ in
                guard let data else { c.resume(returning: nil); return }
                let ext = uti.flatMap { UTType($0)?.preferredFilenameExtension } ?? "jpg"
                c.resume(returning: (data, ext == "jpeg" ? "jpg" : ext))
            }
        }
    }
}

/// Face ID on open, and after a while in the background. Content is hidden in the app switcher.
@MainActor @Observable
final class LockModel {
    private(set) var locked = Settings.lockEnabled
    private(set) var obscured = false
    @ObservationIgnored private var backgroundSince: Date?
    @ObservationIgnored private var asking = false

    func sceneChanged(to phase: ScenePhaseValue) {
        switch phase {
        case .background:
            backgroundSince = Date()
            if Settings.lockEnabled { obscured = true }
        case .inactive:
            if Settings.lockEnabled { obscured = true }
        case .active:
            if Settings.lockEnabled, let since = backgroundSince, Date().timeIntervalSince(since) >= Settings.lockAfter { locked = true }
            backgroundSince = nil
            obscured = false
            if locked { unlock() }
        }
    }

    func unlock() {
        guard locked, !asking else { return }
        guard Settings.lockEnabled else { locked = false; return }
        asking = true
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your journal") { ok, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.asking = false
                    if ok { self.locked = false }
                }
            }
        }
    }

    func setEnabled(_ on: Bool) {
        Settings.lockEnabled = on
        if !on { locked = false }
    }
}

enum ScenePhaseValue { case active, inactive, background }

import AppKit
import UnspoolCore
import CoreLocation
import EventKit
import AVFoundation
import ImageIO
import Photos
import UniformTypeIdentifiers

/// Photos taken on a day (the Mac's Photos library; with iCloud Photos that includes the
/// iPhone's). Nothing here runs until the Memories panel asks.
@MainActor
enum PhotoSource {
    enum Access { case allowed, ask, denied }

    static var access: Access {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited: return .allowed
        case .notDetermined: return .ask
        default: return .denied
        }
    }

    static func requestAccess(_ done: @escaping @MainActor () -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { done() } }
        }
    }

    static func photos(in day: DateInterval, limit: Int = 48) -> [PHAsset] {
        let options = PHFetchOptions()
        // Photos and videos.
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@ AND (mediaType == %d OR mediaType == %d)",
                                        day.start as NSDate, day.end as NSDate, PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        options.fetchLimit = limit
        var out: [PHAsset] = []
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in out.append(asset) }
        return out
    }

    static func thumbnail(_ asset: PHAsset, side: CGFloat, _ done: @escaping @MainActor (NSImage) -> Void) {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: side * 2, height: side * 2),
                                              contentMode: .aspectFill, options: options) { image, _ in
            guard let image else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(image) } }
        }
    }

    /// The photo as a JPEG at most 2400 px on the long side (smaller vault, opens anywhere,
    /// no HEIC surprises in other apps). Location metadata is not copied.
    static func jpeg(_ asset: PHAsset, _ done: @escaping @MainActor (Data?) -> Void) {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.version = .current
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
            let jpeg = data.flatMap { Self.encodeJPEG($0) }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(jpeg) } }
        }
    }

    /// A video from Photos as a .mov in a temporary folder, as recorded (no re-encoding), without
    /// where it was filmed (like photos, location isn't copied). Slow-mo and edits are rendered.
    static func video(_ asset: PHAsset, _ done: @escaping @MainActor (URL?) -> Void) {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.version = .current
        options.deliveryMode = .highQualityFormat
        PHImageManager.default().requestExportSession(forVideo: asset, options: options, exportPreset: AVAssetExportPresetPassthrough) { session, _ in
            guard let session else { DispatchQueue.main.async { MainActor.assumeIsolated { done(nil) } }; return }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("video.mov")
            session.outputURL = url
            session.outputFileType = .mov
            session.metadataItemFilter = .forSharing()
            session.exportAsynchronously {
                let ok = session.status == .completed
                DispatchQueue.main.async { MainActor.assumeIsolated { done(ok ? url : nil) } }
            }
        }
    }

    nonisolated static func encodeJPEG(_ data: Data, maxPixels: Int = 2400) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}

/// Where you were: photo locations grouped into places, named by reverse geocoding.
@MainActor
final class PlaceNamer {
    private let geocoder = CLGeocoder()
    private var cancelled = false

    /// Groups photos taken within ~400 m, names up to 6 groups, one request at a time
    /// (Apple's geocoder is rate limited).
    func places(from assets: [PHAsset], _ done: @escaping @MainActor ([(place: Place, time: Date)]) -> Void) {
        var spots: [(CLLocation, Date)] = []
        for asset in assets {
            guard let location = asset.location, let date = asset.creationDate else { continue }
            if !spots.contains(where: { $0.0.distance(from: location) < 400 }) { spots.append((location, date)) }
            if spots.count == 6 { break }
        }
        var named: [(place: Place, time: Date)] = []
        func next(_ i: Int) {
            guard !cancelled else { return }
            guard i < spots.count else { done(named); return }
            geocoder.reverseGeocodeLocation(spots[i].0) { [weak self] marks, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, !self.cancelled else { return }
                        if let mark = marks?.first, let place = Self.place(for: mark, at: spots[i].0),
                           !named.contains(where: { $0.place.name == place.name }) {
                            named.append((place, spots[i].1))
                            done(named)
                        }
                        next(i + 1)
                    }
                }
            }
        }
        next(0)
    }

    func cancel() {
        cancelled = true
        geocoder.cancelGeocode()
    }

    /// "Blue Tokai, Bengaluru": the spot (or street) and the city, at the spot's own coordinates.
    static func place(for mark: CLPlacemark, at location: CLLocation) -> Place? {
        // A house number ("290, 5th Main") isn't a name: drop it, or fall back to the neighbourhood.
        let named = [mark.areasOfInterest?.first, mark.name].compactMap { $0 }.map { name in
            name.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !($0.first?.isNumber ?? true) }.joined(separator: ", ")
        }.first { !$0.isEmpty }
        let label = Place.label([named ?? mark.subLocality ?? mark.thoroughfare, mark.locality])
        guard !label.isEmpty else { return nil }
        return Place(name: label, latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
    }
}

/// "Where I Am": one location fix, named by Apple's geocoder. Asks for permission the first time.
@MainActor
final class WhereIAm: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()
    private var done: ((Place?, String?) -> Void)?
    private var keepAlive: WhereIAm?

    /// `done` gets the place, or a sentence saying why there isn't one.
    static func find(_ done: @escaping (Place?, String?) -> Void) {
        let w = WhereIAm()
        w.done = done
        w.keepAlive = w
        w.start()
    }

    private func start() {
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.finish(nil, "Couldn't find where you are") }
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .denied, .restricted: denied()
        default: manager.requestLocation()
        }
    }

    private func denied() {
        finish(nil, "Location is off for \(Settings.appName) (System Settings › Privacy & Security)")
    }

    private func finish(_ place: Place?, _ problem: String?) {
        guard let done else { return }
        self.done = nil
        done(place, problem)
        keepAlive = nil
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            guard done != nil else { return }
            switch manager.authorizationStatus {
            case .notDetermined: break
            case .denied, .restricted: denied()
            default: manager.requestLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        MainActor.assumeIsolated {
            guard done != nil else { return }
            geocoder.reverseGeocodeLocation(location) { [weak self] marks, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        let place = marks?.first.flatMap { PlaceNamer.place(for: $0, at: location) }
                        self?.finish(place, place == nil ? "Couldn't name this place" : nil)
                    }
                }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { finish(nil, "Couldn't find where you are") }
    }
}

/// Calendar events on a day (every calendar the Mac syncs: iCloud, Google, Exchange…).
@MainActor
enum CalendarSource {
    static var access: PhotoSource.Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .allowed
        case .notDetermined: return .ask
        default: return .denied
        }
    }

    static func requestAccess(_ done: @escaping @MainActor () -> Void) {
        EKEventStore().requestFullAccessToEvents { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { done() } }
        }
    }

    static func events(in day: DateInterval) -> [EKEvent] {
        let store = EKEventStore()
        let predicate = store.predicateForEvents(withStart: day.start, end: day.end, calendars: nil)
        var seen = Set<String>()
        return store.events(matching: predicate)
            .sorted { ($0.isAllDay ? 0 : 1, $0.startDate) < ($1.isAllDay ? 0 : 1, $1.startDate) }
            .filter { seen.insert(($0.title ?? "") + "\($0.startDate.timeIntervalSince1970)").inserted }
    }
}

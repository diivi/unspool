import CoreLocation
import UnspoolCore
import MapKit

/// "Where I am": one location fix, named by Apple Maps ("Blue Tokai, Bengaluru").
@MainActor
enum Places {
    static func current() async -> Place? {
        guard let location = await OneShotLocation().fetch() else { return nil }
        return await place(at: location)
    }

    /// Named by Apple Maps, at the spot itself (not wherever Maps puts the street).
    static func place(at location: CLLocation) async -> Place? {
        guard let name = await name(for: location) else { return nil }
        return Place(name: name, latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
    }

    /// The place's name and city, or the street address when it isn't a named place.
    static func name(for location: CLLocation) async -> String? {
        guard let request = MKReverseGeocodingRequest(location: location),
              let item = try? await request.mapItems.first else { return nil }
        let city = item.addressRepresentations?.cityName
        let label = Place.label([item.name ?? item.address?.shortAddress, city])
        return label.isEmpty ? nil : label
    }
}

/// Asks for permission if needed, then for one location.
@MainActor
private final class OneShotLocation: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation?, Never>?
    private var keepAlive: OneShotLocation?

    func fetch() async -> CLLocation? {
        await withCheckedContinuation { c in
            continuation = c
            keepAlive = self
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            switch manager.authorizationStatus {
            case .notDetermined: manager.requestWhenInUseAuthorization()
            case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
            default: finish(nil)
            }
        }
    }

    private func finish(_ location: CLLocation?) {
        continuation?.resume(returning: location)
        continuation = nil
        keepAlive = nil
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            guard continuation != nil else { return }
            switch manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
            case .notDetermined: break
            default: finish(nil)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { finish(locations.last) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { finish(nil) }
    }
}

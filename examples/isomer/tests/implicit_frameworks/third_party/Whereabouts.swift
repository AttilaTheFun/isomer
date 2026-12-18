// A third-party library that uses Core Location, written for Apple's
// platforms: it imports CoreLocation and its BUILD file names no dependency.
// An app that links it declares the location permission (`location` on
// isomer_android_app), as an iOS app declares it in its Info.plist.
import CoreLocation

/// Where the device is, as far as Core Location is asked.
public final class Whereabouts {
    public let manager = CLLocationManager()

    public init() {
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    /// Asks for the location while the app is in use, and starts updates.
    public func start() {
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    /// How far a coordinate is from Null Island, in meters.
    public static func distanceFromOrigin(_ coordinate: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            .distance(from: CLLocation(latitude: 0, longitude: 0))
    }
}

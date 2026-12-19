// A third-party library that uses Core Location's values, as a map does,
// written for Apple's platforms: it imports CoreLocation, names no
// dependency, and never asks for the device's location. An app that links it
// declares no location permission, as on iOS, where only CLLocationManager
// needs the Info.plist key.
import CoreLocation

/// A place on a map.
public struct Place {
    public var name: String
    public var coordinate: CLLocationCoordinate2D

    public init(name: String, latitude: CLLocationDegrees, longitude: CLLocationDegrees) {
        self.name = name
        coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// How far it is from another place, in meters.
    public func distance(to other: Place) -> CLLocationDistance {
        CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            .distance(from: CLLocation(latitude: other.coordinate.latitude, longitude: other.coordinate.longitude))
    }
}

// Core Location off Apple's platforms: Apple's API (a strict subset of its
// interface), reading the location provider IsomerCoreLocation holds: the
// browser's Geolocation, Android's LocationManager, or an app's own. On
// Apple's platforms an app imports Apple's CoreLocation.
//
// What's here: CLLocationManager and its delegate (authorization, one fix,
// continuous updates), CLLocation, CLLocationCoordinate2D, CLError, and the
// accuracy and distance constants. Not yet: heading, region monitoring,
// beacons, visits, significant-change updates, geocoding,
// CLLocationUpdate.liveUpdates and background updates.
//
// A CLLocationManager is used from the main thread, and calls its delegate
// there (Apple's calls it on the thread whose run loop made it, the main
// thread in practice).

@_exported import Foundation
internal import IsomerCoreLocation

public typealias CLLocationDegrees = Double
public typealias CLLocationAccuracy = Double
public typealias CLLocationSpeed = Double
public typealias CLLocationSpeedAccuracy = Double
public typealias CLLocationDirection = Double
public typealias CLLocationDirectionAccuracy = Double
public typealias CLLocationDistance = Double

public let kCLDistanceFilterNone: CLLocationDistance = -1
public let kCLLocationAccuracyBestForNavigation: CLLocationAccuracy = -2
public let kCLLocationAccuracyBest: CLLocationAccuracy = -1
public let kCLLocationAccuracyNearestTenMeters: CLLocationAccuracy = 10
public let kCLLocationAccuracyHundredMeters: CLLocationAccuracy = 100
public let kCLLocationAccuracyKilometer: CLLocationAccuracy = 1000
public let kCLLocationAccuracyThreeKilometers: CLLocationAccuracy = 3000
public let kCLLocationAccuracyReduced: CLLocationAccuracy = 3000
public let CLLocationDistanceMax: CLLocationDistance = .greatestFiniteMagnitude
public let CLTimeIntervalMax: TimeInterval = .greatestFiniteMagnitude

// MARK: Coordinates

public struct CLLocationCoordinate2D: @unchecked Sendable {
    public var latitude: CLLocationDegrees
    public var longitude: CLLocationDegrees

    public init() {
        latitude = 0
        longitude = 0
    }

    public init(latitude: CLLocationDegrees, longitude: CLLocationDegrees) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

public let kCLLocationCoordinate2DInvalid = CLLocationCoordinate2D(latitude: -180, longitude: -180)

/// Whether the coordinate is a place: latitude within ±90°, longitude
/// within ±180°.
public func CLLocationCoordinate2DIsValid(_ coord: CLLocationCoordinate2D) -> Bool {
    (-90...90).contains(coord.latitude) && (-180...180).contains(coord.longitude)
}

public func CLLocationCoordinate2DMake(_ latitude: CLLocationDegrees, _ longitude: CLLocationDegrees) -> CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
}

// MARK: Authorization and errors

public enum CLAuthorizationStatus: Int32, @unchecked Sendable {
    case notDetermined = 0
    case restricted = 1
    case denied = 2
    case authorizedAlways = 3
    case authorizedWhenInUse = 4
}

public enum CLAccuracyAuthorization: Int, @unchecked Sendable {
    case fullAccuracy = 0
    case reducedAccuracy = 1
}

public let kCLErrorDomain: String = "kCLErrorDomain"

/// Apple's shape: a code, and what went wrong in `userInfo` under
/// "NSLocalizedDescription".
public struct CLError: Error, Hashable, @unchecked Sendable {
    public enum Code: Int, @unchecked Sendable, Equatable {
        case locationUnknown = 0
        case denied = 1
        case network = 2
    }

    public let code: Code
    public let userInfo: [String: Any]

    public init(_ code: Code, userInfo: [String: Any] = [:]) {
        self.code = code
        self.userInfo = userInfo
    }

    public static var errorDomain: String { kCLErrorDomain }
    public var errorCode: Int { code.rawValue }
    public var errorUserInfo: [String: Any] { userInfo }

    public static var locationUnknown: CLError.Code { .locationUnknown }
    public static var denied: CLError.Code { .denied }
    public static var network: CLError.Code { .network }

    public static func == (lhs: CLError, rhs: CLError) -> Bool {
        lhs.code == rhs.code
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(code)
    }
}

// MARK: Locations

open class CLLocation: NSObject, @unchecked Sendable {
    open private(set) var coordinate: CLLocationCoordinate2D
    open private(set) var altitude: CLLocationDistance
    open private(set) var ellipsoidalAltitude: CLLocationDistance
    open private(set) var horizontalAccuracy: CLLocationAccuracy
    open private(set) var verticalAccuracy: CLLocationAccuracy
    open private(set) var course: CLLocationDirection
    open private(set) var courseAccuracy: CLLocationDirectionAccuracy
    open private(set) var speed: CLLocationSpeed
    open private(set) var speedAccuracy: CLLocationSpeedAccuracy
    open private(set) var timestamp: Date

    public init(latitude: CLLocationDegrees, longitude: CLLocationDegrees) {
        coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        altitude = 0
        ellipsoidalAltitude = 0
        horizontalAccuracy = 0
        verticalAccuracy = -1
        course = -1
        courseAccuracy = -1
        speed = -1
        speedAccuracy = -1
        timestamp = Date()
        super.init()
    }

    public init(
        coordinate: CLLocationCoordinate2D, altitude: CLLocationDistance, horizontalAccuracy hAccuracy: CLLocationAccuracy,
        verticalAccuracy vAccuracy: CLLocationAccuracy, timestamp: Date
    ) {
        self.coordinate = coordinate
        self.altitude = altitude
        ellipsoidalAltitude = altitude
        horizontalAccuracy = hAccuracy
        verticalAccuracy = vAccuracy
        course = -1
        courseAccuracy = -1
        speed = -1
        speedAccuracy = -1
        self.timestamp = timestamp
        super.init()
    }

    public init(
        coordinate: CLLocationCoordinate2D, altitude: CLLocationDistance, horizontalAccuracy hAccuracy: CLLocationAccuracy,
        verticalAccuracy vAccuracy: CLLocationAccuracy, course: CLLocationDirection, speed: CLLocationSpeed, timestamp: Date
    ) {
        self.coordinate = coordinate
        self.altitude = altitude
        ellipsoidalAltitude = altitude
        horizontalAccuracy = hAccuracy
        verticalAccuracy = vAccuracy
        self.course = course
        courseAccuracy = -1
        self.speed = speed
        speedAccuracy = -1
        self.timestamp = timestamp
        super.init()
    }

    public init(
        coordinate: CLLocationCoordinate2D, altitude: CLLocationDistance, horizontalAccuracy hAccuracy: CLLocationAccuracy,
        verticalAccuracy vAccuracy: CLLocationAccuracy, course: CLLocationDirection,
        courseAccuracy: CLLocationDirectionAccuracy, speed: CLLocationSpeed, speedAccuracy: CLLocationSpeedAccuracy,
        timestamp: Date
    ) {
        self.coordinate = coordinate
        self.altitude = altitude
        ellipsoidalAltitude = altitude
        horizontalAccuracy = hAccuracy
        verticalAccuracy = vAccuracy
        self.course = course
        self.courseAccuracy = courseAccuracy
        self.speed = speed
        self.speedAccuracy = speedAccuracy
        self.timestamp = timestamp
        super.init()
    }

    /// From a provider's fix.
    init(_ fix: IsomerLocationFix) {
        coordinate = CLLocationCoordinate2D(latitude: fix.latitude, longitude: fix.longitude)
        altitude = fix.altitude
        ellipsoidalAltitude = fix.ellipsoidalAltitude
        horizontalAccuracy = fix.horizontalAccuracy
        verticalAccuracy = fix.verticalAccuracy
        course = fix.course
        courseAccuracy = fix.courseAccuracy
        speed = fix.speed
        speedAccuracy = fix.speedAccuracy
        timestamp = Date(timeIntervalSince1970: fix.timestamp)
        super.init()
    }

    /// The distance in meters along the earth's surface, a sphere of the
    /// WGS 84 ellipsoid's mean radius (haversine): within 0.5% of the
    /// ellipsoid's distance.
    open func distance(from location: CLLocation) -> CLLocationDistance {
        let radians = Double.pi / 180
        let lat1 = coordinate.latitude * radians, lat2 = location.coordinate.latitude * radians
        let dLat = lat2 - lat1
        let dLon = (location.coordinate.longitude - coordinate.longitude) * radians
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * 6_371_008.8 * atan2(a.squareRoot(), (1 - a).squareRoot())
    }

    override open var description: String {
        func signed(_ value: Double) -> String { value < 0 ? "\(value)" : "+\(value)" }
        return "<\(signed(coordinate.latitude)),\(signed(coordinate.longitude))> +/- \(horizontalAccuracy)m"
            + " (speed \(speed) mps / course \(course)) @ \(timestamp)"
    }
}

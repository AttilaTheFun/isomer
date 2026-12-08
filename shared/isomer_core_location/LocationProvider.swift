// IsomerCoreLocation: what Isomer's CoreLocation reads of the platform, off
// Apple's platforms. A location provider (the browser's Geolocation, Android's
// LocationManager, an app's own) is installed once per process; every
// CLLocationManager shares it through the center below, which asks the
// provider for the strictest accuracy any of them wants and hands each its
// fixes. CoreLocation's API is Apple's alone; installing a provider, and
// what a provider reports, is this module's.
//
// An app with a location stack of its own (its own policies, a fused
// provider, a test route) installs its provider here before its first
// CLLocationManager asks, and Isomer's platform provider is not used:
//
//     IsomerCoreLocation.install(MyLocationProvider())
//
// With no provider (Linux, Windows, a headless test with none installed),
// location services are off: authorization is `.restricted`, and a request
// fails with CLError.denied. Nothing makes up a location.

/// Whether the app may have the user's location, as Apple's
/// CLAuthorizationStatus counts it.
public enum IsomerLocationAuthorization: Int32, Sendable {
    case notDetermined = 0
    case restricted = 1
    case denied = 2
    case authorizedAlways = 3
    case authorizedWhenInUse = 4

    /// Whether fixes may be asked for.
    public var isAuthorized: Bool { self == .authorizedAlways || self == .authorizedWhenInUse }
}

/// One location, as a provider reports it. Unknown values are negative, as
/// CLLocation has them: an accuracy, a course, a speed below 0 is invalid.
public struct IsomerLocationFix: Sendable, Equatable {
    public var latitude: Double
    public var longitude: Double
    /// Meters above sea level; valid where `verticalAccuracy` is 0 or more.
    public var altitude: Double
    /// Meters above the WGS 84 ellipsoid.
    public var ellipsoidalAltitude: Double
    /// Meters, the radius of uncertainty; negative when the coordinate is invalid.
    public var horizontalAccuracy: Double
    public var verticalAccuracy: Double
    /// Degrees clockwise from true north, 0 to 360; negative when unknown.
    public var course: Double
    public var courseAccuracy: Double
    /// Meters per second; negative when unknown.
    public var speed: Double
    public var speedAccuracy: Double
    /// When it was measured, in seconds since 1970 (UTC).
    public var timestamp: Double

    public init(
        latitude: Double, longitude: Double, altitude: Double = 0, ellipsoidalAltitude: Double = 0,
        horizontalAccuracy: Double, verticalAccuracy: Double = -1,
        course: Double = -1, courseAccuracy: Double = -1, speed: Double = -1, speedAccuracy: Double = -1,
        timestamp: Double
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.ellipsoidalAltitude = ellipsoidalAltitude
        self.horizontalAccuracy = horizontalAccuracy
        self.verticalAccuracy = verticalAccuracy
        self.course = course
        self.courseAccuracy = courseAccuracy
        self.speed = speed
        self.speedAccuracy = speedAccuracy
        self.timestamp = timestamp
    }
}

/// How fine and how often: CLLocationManager's `desiredAccuracy` (meters;
/// Apple's negative constants for the best) and `distanceFilter` (meters
/// between fixes; negative for every fix).
public struct IsomerLocationRequest: Sendable, Equatable {
    public var desiredAccuracy: Double
    public var distanceFilter: Double

    public init(desiredAccuracy: Double, distanceFilter: Double) {
        self.desiredAccuracy = desiredAccuracy
        self.distanceFilter = distanceFilter
    }

    /// The finer of two requests: the smaller accuracy (Apple's best
    /// constants are negative, so smaller is finer) and the smaller filter.
    public func merged(with other: IsomerLocationRequest) -> IsomerLocationRequest {
        IsomerLocationRequest(
            desiredAccuracy: min(desiredAccuracy, other.desiredAccuracy),
            distanceFilter: min(distanceFilter, other.distanceFilter))
    }
}

/// Why a location couldn't be had, as CLError.Code counts it.
public enum IsomerLocationFailure: Int, Sendable {
    /// No fix yet; updates go on (CLError.locationUnknown).
    case locationUnknown = 0
    /// Not allowed: by the user, by the system, or no provider (CLError.denied).
    case denied = 1
    /// The network a fix needed failed (CLError.network).
    case network = 2
}

/// A platform's (or an app's) source of locations. Called on the main
/// thread; it reports on the main thread through `IsomerCoreLocation`'s
/// `provider…` functions.
@MainActor
public protocol IsomerLocationProvider: AnyObject {
    /// Whether the device's location services are on at all.
    var servicesEnabled: Bool { get }
    var authorization: IsomerLocationAuthorization { get }
    /// Whether only an approximate location is allowed (Android's coarse
    /// permission, iOS's reduced accuracy).
    var reducedAccuracy: Bool { get }
    /// Asks the user (where the platform asks); the answer comes as
    /// `providerAuthorizationChanged()`. Nothing happens where it is
    /// already determined.
    func requestAuthorization(always: Bool)
    /// Starts (or changes) continuous updates; fixes come as
    /// `providerUpdated(_:)` until `stopUpdates()`.
    func startUpdates(_ request: IsomerLocationRequest)
    func stopUpdates()
    /// One fix, as soon as one is good enough (or the best had in a few
    /// seconds): `providerUpdated(_:)` once, or `providerFailed`.
    func requestLocation(_ request: IsomerLocationRequest)
}

/// What a CLLocationManager is to the center: told of authorization changes,
/// fixes and failures. CoreLocation's.
@MainActor
public protocol IsomerLocationClient: AnyObject {
    /// Its request while it wants continuous updates, else nil.
    var continuousRequest: IsomerLocationRequest? { get }
    /// Its request while it waits for one fix (`requestLocation()`), else nil.
    var oneShotRequest: IsomerLocationRequest? { get }
    func centerUpdated(_ fixes: [IsomerLocationFix])
    func centerFailed(_ failure: IsomerLocationFailure, message: String)
    func centerAuthorizationChanged()
}

/// The process's provider and the managers reading it.
@MainActor
public enum IsomerCoreLocation {
    /// The installed provider, or the platform's (`platformProvider`) the first
    /// time one is needed; nil where there is none.
    public static var provider: (any IsomerLocationProvider)? {
        if let installed { return installed }
        if let make = platformProvider {
            platformProvider = nil
            installed = make()
        }
        return installed
    }

    private static var installed: (any IsomerLocationProvider)?

    /// Makes the platform's provider when first needed: set by the
    /// platform's runtime as it starts (Android's, the web's). An app's own
    /// provider, installed with `install(_:)`, wins over it.
    public static var platformProvider: (() -> any IsomerLocationProvider)?

    /// Installs `provider` as the process's: an app's own, or a host's.
    /// Every manager reads it from now on; one updating continues on it.
    public static func install(_ provider: any IsomerLocationProvider) {
        let wasUpdating = updating
        if wasUpdating { installed?.stopUpdates() }
        installed = provider
        platformProvider = nil
        current = nil
        updating = false
        refresh()
        for client in liveClients { client.centerAuthorizationChanged() }
    }

    /// The last fix any provider reported in this process (CLLocationManager's
    /// `location`).
    public private(set) static var lastFix: IsomerLocationFix?

    // MARK: What providers report

    /// New fixes, oldest first.
    public static func providerUpdated(_ fixes: [IsomerLocationFix]) {
        guard let last = fixes.last else { return }
        lastFix = last
        oneShotPending = false
        let clients = liveClients
        // A one-shot request is answered once; the provider stops if no one
        // else wants fixes.
        for client in clients where client.continuousRequest != nil || client.oneShotRequest != nil {
            client.centerUpdated(fixes)
        }
        refresh()
    }

    /// A failure; `.denied` ends every request (the user said no).
    public static func providerFailed(_ failure: IsomerLocationFailure, message: String = "") {
        oneShotPending = false
        for client in liveClients where client.continuousRequest != nil || client.oneShotRequest != nil {
            client.centerFailed(failure, message: message)
        }
        refresh()
    }

    /// The provider's authorization changed (or was first determined).
    public static func providerAuthorizationChanged() {
        for client in liveClients { client.centerAuthorizationChanged() }
        refresh()
    }

    // MARK: Managers

    private final class WeakClient {
        weak var client: (any IsomerLocationClient)?
        init(_ client: any IsomerLocationClient) { self.client = client }
    }

    private static var clients: [WeakClient] = []
    private static var current: IsomerLocationRequest?
    private static var updating = false

    private static var liveClients: [any IsomerLocationClient] {
        clients.removeAll { $0.client == nil }
        return clients.compactMap(\.client)
    }

    /// A manager that may want fixes.
    public static func register(_ client: any IsomerLocationClient) {
        guard !liveClients.contains(where: { $0 === client }) else { return }
        clients.append(WeakClient(client))
    }

    /// A manager gone: what it wanted goes with it.
    public static func unregister(_ client: any IsomerLocationClient) {
        clients.removeAll { $0.client == nil || $0.client === client }
        refresh()
    }

    /// Asks the provider for what the managers want now: continuous updates
    /// at the finest request among them, one fix, or nothing.
    public static func refresh() {
        guard let provider = self.provider else { return }
        let clients = liveClients
        let continuous = clients.compactMap(\.continuousRequest).reduce(nil) { merged, request in
            merged.map { $0.merged(with: request) } ?? request
        }
        let oneShot = clients.compactMap(\.oneShotRequest).reduce(nil) { merged, request in
            merged.map { $0.merged(with: request) } ?? request
        }
        guard provider.authorization.isAuthorized else {
            if updating {
                provider.stopUpdates()
                updating = false
                current = nil
            }
            return
        }
        if let continuous {
            // A one-shot request beside continuous updates is answered by
            // their next fix, at the finer of the two.
            let request = oneShot.map { continuous.merged(with: $0) } ?? continuous
            if !updating || current != request {
                provider.startUpdates(request)
                updating = true
                current = request
            }
            return
        }
        if updating {
            provider.stopUpdates()
            updating = false
            current = nil
        }
        if let oneShot, !oneShotPending {
            oneShotPending = true
            provider.requestLocation(oneShot)
        }
    }

    /// A one-shot request is with the provider; cleared by its answer (a
    /// fix or a failure).
    private static var oneShotPending = false

    /// For tests: forgets the provider, the managers and the last fix.
    public static func reset() {
        installed = nil
        platformProvider = nil
        clients = []
        current = nil
        updating = false
        oneShotPending = false
        lastFix = nil
    }
}

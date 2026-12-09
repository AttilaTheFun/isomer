// CLLocationManager and its delegate over IsomerCoreLocation's provider. All
// of a process's managers share one provider (IsomerCoreLocation's center):
// it runs at the finest accuracy any of them wants, and each manager hands
// its delegate the fixes its own `distanceFilter` lets through.

internal import IsomerCoreLocation

public protocol CLLocationManagerDelegate: NSObjectProtocol {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation])
    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error)
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager)
}

// Apple's methods are optional: a delegate implements the ones it wants.
extension CLLocationManagerDelegate {
    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}
    public func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {}
    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {}
}

open class CLLocationManager: NSObject {
    weak open var delegate: (any CLLocationManagerDelegate)?

    /// Meters; Apple's `kCLLocationAccuracy…` constants.
    open var desiredAccuracy: CLLocationAccuracy = kCLLocationAccuracyBest {
        didSet { onMain { $0.refresh() } }
    }

    /// Meters a fix must move from the last one delivered;
    /// `kCLDistanceFilterNone` for every fix.
    open var distanceFilter: CLLocationDistance = kCLDistanceFilterNone {
        didSet { onMain { $0.refresh() } }
    }

    /// The link to the process's provider (a main-actor object of
    /// IsomerCoreLocation's; nothing of it is CoreLocation's API).
    private let client: ManagerClient

    public override init() {
        client = ManagerClient()
        super.init()
        client.manager = self
        let client = client
        // Joins the center on the main actor's next turn, where, as Apple's,
        // the delegate (set by then) hears the authorization.
        Task { @MainActor in
            IsomerCoreLocation.register(client)
            client.authorizationChanged()
        }
    }

    deinit {
        let client = client
        Task { @MainActor in IsomerCoreLocation.unregister(client) }
    }

    /// Whether the device's location services are on. From any thread (Apple
    /// asks apps to call it off the main thread).
    open class func locationServicesEnabled() -> Bool {
        read(\.servicesEnabled)
    }

    open var authorizationStatus: CLAuthorizationStatus {
        guard let status = Self.read(\.authorization) else { return .restricted }
        return CLAuthorizationStatus(rawValue: status.rawValue) ?? .notDetermined
    }

    open var accuracyAuthorization: CLAccuracyAuthorization {
        Self.read(\.reducedAccuracy) ? .reducedAccuracy : .fullAccuracy
    }

    /// The most recent location any manager in the process received.
    open var location: CLLocation? {
        Self.read(\.lastFix).map(CLLocation.init)
    }

    /// The center's state as of its last change, from any thread.
    private static func read<T>(_ field: KeyPath<IsomerLocationSnapshot, T>) -> T {
        IsomerCoreLocation.snapshot()[keyPath: field]
    }

    open func requestWhenInUseAuthorization() {
        onMain { _ in IsomerCoreLocation.provider?.requestAuthorization(always: false) }
    }

    open func requestAlwaysAuthorization() {
        onMain { _ in IsomerCoreLocation.provider?.requestAuthorization(always: true) }
    }

    /// One location, to the delegate's `didUpdateLocations` (or its
    /// `didFailWithError`), then nothing more.
    open func requestLocation() {
        onMain { $0.requestOne() }
    }

    open func startUpdatingLocation() {
        onMain { $0.start() }
    }

    open func stopUpdatingLocation() {
        onMain { $0.stop() }
    }

    /// Runs `work` with the client on the main actor's next turn, where the
    /// center lives, from whatever thread the manager is used on. As with
    /// Apple's, what a request brings comes later, through the delegate.
    private func onMain(_ work: @escaping @MainActor @Sendable (ManagerClient) -> Void) {
        let client = client
        let request = IsomerLocationRequest(desiredAccuracy: desiredAccuracy, distanceFilter: distanceFilter)
        Task { @MainActor in
            client.request = request
            work(client)
        }
    }
}

/// A manager to IsomerCoreLocation's center: what it wants, and its
/// delegate's calls.
@MainActor
final class ManagerClient: IsomerLocationClient {
    /// Set once, by the manager's init, before the client is shared.
    nonisolated(unsafe) weak var manager: CLLocationManager?
    var request = IsomerLocationRequest(desiredAccuracy: kCLLocationAccuracyBest, distanceFilter: kCLDistanceFilterNone)
    private var updating = false
    private var wantsOne = false
    /// The last location handed to the delegate (`distanceFilter` measures
    /// from it).
    private var lastDelivered: CLLocation?

    nonisolated init() {}

    var continuousRequest: IsomerLocationRequest? { updating ? request : nil }
    var oneShotRequest: IsomerLocationRequest? { wantsOne ? request : nil }

    func refresh() {
        IsomerCoreLocation.refresh()
    }

    func start() {
        updating = true
        if !denyIfUnauthorized() { IsomerCoreLocation.refresh() }
    }

    func stop() {
        updating = false
        lastDelivered = nil
        IsomerCoreLocation.refresh()
    }

    func requestOne() {
        wantsOne = true
        if !denyIfUnauthorized() { IsomerCoreLocation.refresh() }
    }

    /// Fails what is asked for with CLError.denied where it can't be had (no
    /// provider, or denied or restricted), on a later turn as Apple's does.
    /// Not yet determined, it waits for the user's answer.
    private func denyIfUnauthorized() -> Bool {
        guard let provider = IsomerCoreLocation.provider else {
            later { $0.fail(.denied, message: "no location provider on this platform") }
            return true
        }
        switch provider.authorization {
        case .denied, .restricted:
            later { $0.fail(.denied, message: "location access is \(provider.authorization)") }
            return true
        case .notDetermined, .authorizedAlways, .authorizedWhenInUse:
            return false
        }
    }

    private func later(_ work: @escaping @MainActor (ManagerClient) -> Void) {
        Task { @MainActor [weak self] in
            if let self { work(self) }
        }
    }

    private func fail(_ failure: IsomerLocationFailure, message: String) {
        guard updating || wantsOne, let manager else { return }
        wantsOne = false
        let code = CLError.Code(rawValue: failure.rawValue) ?? .locationUnknown
        let error = CLError(code, userInfo: message.isEmpty ? [:] : ["NSLocalizedDescription": message])
        manager.delegate?.locationManager(manager, didFailWithError: error)
    }

    // MARK: IsomerLocationClient

    func centerUpdated(_ fixes: [IsomerLocationFix]) {
        guard let manager else { return }
        var locations: [CLLocation] = []
        if updating {
            for fix in fixes {
                let location = CLLocation(fix)
                if request.distanceFilter < 0 || lastDelivered.map({ location.distance(from: $0) >= request.distanceFilter }) ?? true {
                    locations.append(location)
                    lastDelivered = location
                }
            }
        }
        if wantsOne {
            wantsOne = false
            if locations.isEmpty, let last = fixes.last { locations = [CLLocation(last)] }
        }
        guard !locations.isEmpty else { return }
        manager.delegate?.locationManager(manager, didUpdateLocations: locations)
    }

    func centerFailed(_ failure: IsomerLocationFailure, message: String) {
        // While updating, a missing fix isn't the end: updates go on.
        if failure == .locationUnknown, updating, !wantsOne {
            guard let manager else { return }
            manager.delegate?.locationManager(manager, didFailWithError: CLError(.locationUnknown))
            return
        }
        fail(failure, message: message)
    }

    func centerAuthorizationChanged() {
        authorizationChanged()
        if let status = IsomerCoreLocation.provider?.authorization, status == .denied || status == .restricted {
            fail(.denied, message: "location access is \(status)")
        }
    }

    func authorizationChanged() {
        guard let manager else { return }
        manager.delegate?.locationManagerDidChangeAuthorization(manager)
    }
}

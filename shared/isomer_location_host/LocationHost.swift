// The hosts' side of Isomer's CoreLocation: the swift_ffi interface a host
// implements where the app's Swift can't reach the platform's location
// services itself (Android's LocationManager, in Kotlin; the browser's
// Geolocation, in JavaScript), adapted into IsomerCoreLocation's provider.
// Android's runtime hands its host to `installIsomerLocationHost` before the
// runtime starts; a web page injects the browser's under
// `LocationHostKey.isomerLocation` and the runtime installs it when it
// starts (`installInjectedLocationHost`). Either is the platform's provider:
// an app's own, installed with `IsomerCoreLocation.install(_:)`, wins.
//
// One fix and the authorization prompt answer as async calls; continuous
// updates come back through `isomerLocationUpdated`, `isomerLocationFailed`
// and `isomerLocationAuthorizationChanged`, which the host calls on the main
// thread.

import Foundation
import IsomerCoreLocation
import IsomerFFI

/// The key of Isomer's location host among the injected dependencies.
@ExportedEnum
public enum LocationHostKey: String {
    case isomerLocation
}

/// A location as a host reports it (IsomerLocationFix's fields), or why
/// there is none: `failure` is -1 for a fix, else an IsomerLocationFailure
/// (0 unknown, 1 denied, 2 network).
@ExportedStruct
public struct LocationHostFix {
    public let failure: Int32
    public let latitude: Double
    public let longitude: Double
    public let altitude: Double
    public let horizontalAccuracy: Double
    public let verticalAccuracy: Double
    public let course: Double
    public let courseAccuracy: Double
    public let speed: Double
    public let speedAccuracy: Double
    /// Seconds since 1970.
    public let timestamp: Double
}

/// A platform's location services. Called on the main thread.
@ExportedInterface(namespace: "isomer")
public protocol LocationHost {
    /// Whether the device's location services are on.
    func servicesEnabled() -> Bool
    /// An IsomerLocationAuthorization (CLAuthorizationStatus) raw value.
    func authorization() -> Int32
    /// Whether only an approximate location is allowed.
    func reducedAccuracy() -> Bool
    /// Asks the user where the platform asks; answers the authorization
    /// after (as `authorization()`).
    func requestAuthorization(always: Bool) async -> Int32
    /// One location, as soon as one is good enough for `desiredAccuracy`
    /// meters (or the best had in a few seconds).
    func requestLocation(desiredAccuracy: Double) async -> LocationHostFix
    /// Continuous updates, reported through `isomerLocationUpdated` until
    /// `stopUpdates`; a call while updating changes the request.
    func startUpdates(desiredAccuracy: Double, distanceFilter: Double)
    func stopUpdates()
}

/// A fix from continuous updates (or a failure, by `failure`).
@ExportedFunction(namespace: "isomer")
public func isomerLocationUpdated(fix: LocationHostFix) {
    onMain { report(fix) }
}

/// The platform's authorization changed (the user, in the system's settings).
@ExportedFunction(namespace: "isomer")
public func isomerLocationAuthorizationChanged() {
    onMain { IsomerCoreLocation.providerAuthorizationChanged() }
}

/// Installs the host as the platform's location provider (what Android's
/// runtime calls before it starts).
@ExportedFunction(namespace: "isomer")
public func installIsomerLocationHost(host: any LocationHost) {
    let box = HostBox(host)
    onMain { IsomerCoreLocation.platformProvider = { HostLocationProvider(box.host) } }
}

/// Installs what the host injected under `LocationHostKey`'s key, keeping a
/// host already installed where it injected none.
public func installInjectedLocationHost() {
    let key = LocationHostKey.isomerLocation
    if let host = (dependencies[key] as? Lazy<any LocationHost>)?.value ?? dependencies[key] as? any LocationHost {
        installIsomerLocationHost(host: host)
    }
}

/// The host's calls on the main thread, where IsomerCoreLocation is.
private func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread {
        MainActor.assumeIsolated { work() }
    } else {
        DispatchQueue.main.async { work() }
    }
}

private final class HostBox: @unchecked Sendable {
    let host: any LocationHost
    init(_ host: any LocationHost) { self.host = host }
}

@MainActor
private func report(_ fix: LocationHostFix) {
    if fix.failure >= 0 {
        IsomerCoreLocation.providerFailed(IsomerLocationFailure(rawValue: Int(fix.failure)) ?? .locationUnknown)
    } else {
        IsomerCoreLocation.providerUpdated([
            IsomerLocationFix(
                latitude: fix.latitude, longitude: fix.longitude, altitude: fix.altitude, ellipsoidalAltitude: fix.altitude,
                horizontalAccuracy: fix.horizontalAccuracy, verticalAccuracy: fix.verticalAccuracy,
                course: fix.course, courseAccuracy: fix.courseAccuracy, speed: fix.speed, speedAccuracy: fix.speedAccuracy,
                timestamp: fix.timestamp)
        ])
    }
}

/// IsomerCoreLocation's provider over a host.
@MainActor
final class HostLocationProvider: IsomerLocationProvider {
    let host: any LocationHost

    init(_ host: any LocationHost) {
        self.host = host
    }

    var servicesEnabled: Bool { host.servicesEnabled() }
    var authorization: IsomerLocationAuthorization {
        IsomerLocationAuthorization(rawValue: host.authorization()) ?? .notDetermined
    }
    var reducedAccuracy: Bool { host.reducedAccuracy() }

    func requestAuthorization(always: Bool) {
        let box = HostBox(host)
        Task { @MainActor in
            _ = await box.host.requestAuthorization(always: always)
            IsomerCoreLocation.providerAuthorizationChanged()
        }
    }

    func requestLocation(_ request: IsomerLocationRequest) {
        let box = HostBox(host)
        let accuracy = request.desiredAccuracy
        Task { @MainActor in
            report(await box.host.requestLocation(desiredAccuracy: accuracy))
        }
    }

    func startUpdates(_ request: IsomerLocationRequest) {
        host.startUpdates(desiredAccuracy: request.desiredAccuracy, distanceFilter: request.distanceFilter)
    }

    func stopUpdates() {
        host.stopUpdates()
    }
}

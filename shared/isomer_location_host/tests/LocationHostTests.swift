// Which host is CoreLocation's provider: the platform's (what a runtime hands
// to installIsomerLocationHost), and an app's own (installIsomerAppLocationHost,
// or injected on Android), which wins whether it comes before or after.

import Foundation
import IsomerCoreLocation
import IsomerFFI
import IsomerLocationHost
import Testing

/// A host that answers with one authorization, to tell hosts apart.
final class FixedHost: LocationHost, @unchecked Sendable {
    let status: IsomerLocationAuthorization

    init(_ status: IsomerLocationAuthorization) { self.status = status }

    func servicesEnabled() -> Bool { true }
    func authorization() -> Int32 { status.rawValue }
    func reducedAccuracy() -> Bool { false }
    func requestAuthorization(always: Bool) async -> Int32 { status.rawValue }
    func requestLocation(desiredAccuracy: Double) async -> LocationHostFix {
        LocationHostFix(failure: 0, latitude: 0, longitude: 0, altitude: 0, horizontalAccuracy: -1,
                        verticalAccuracy: -1, course: -1, courseAccuracy: -1, speed: -1, speedAccuracy: -1,
                        timestamp: 0)
    }
    func startUpdates(desiredAccuracy: Double, distanceFilter: Double) {}
    func stopUpdates() {}
}

/// The main actor's queued turns (the installs hop there), run.
@MainActor
func settle() async {
    for _ in 0..<10 { await Task.yield() }
}

@MainActor
@Suite(.serialized)
struct LocationHostTests {
    init() { IsomerCoreLocation.reset() }

    @Test func thePlatformsHostIsTheProvider() async {
        installIsomerLocationHost(host: FixedHost(.authorizedWhenInUse))
        await settle()
        #expect(IsomerCoreLocation.snapshot().authorization == .authorizedWhenInUse)
    }

    @Test func anAppsHostAfterThePlatformsWins() async {
        installIsomerLocationHost(host: FixedHost(.authorizedWhenInUse))
        await settle()
        installIsomerAppLocationHost(host: FixedHost(.authorizedAlways))
        await settle()
        #expect(IsomerCoreLocation.snapshot().authorization == .authorizedAlways)
    }

    @Test func anAppsHostBeforeThePlatformsWins() async {
        installIsomerAppLocationHost(host: FixedHost(.authorizedAlways))
        await settle()
        installIsomerLocationHost(host: FixedHost(.authorizedWhenInUse))
        await settle()
        #expect(IsomerCoreLocation.snapshot().authorization == .authorizedAlways)
    }

    @Test func aSecondPlatformHostIsNotTheAppsOwn() async {
        // What 0.68 did with an app's Kotlin host handed over after the
        // runtime's: the platform's provider, made first, stays.
        installIsomerLocationHost(host: FixedHost(.authorizedWhenInUse))
        await settle()
        installIsomerLocationHost(host: FixedHost(.authorizedAlways))
        await settle()
        #expect(IsomerCoreLocation.snapshot().authorization == .authorizedWhenInUse)
    }

    @Test func anInjectedHostIsTheAppsOwnWhereTheRuntimeSaysSo() async {
        installIsomerLocationHost(host: FixedHost(.authorizedWhenInUse))
        await settle()
        let injected = FixedHost(.denied)
        installDependencies([LocationHostKey.isomerLocation: { injected } as () -> any LocationHost])
        installInjectedLocationHost(appsOwn: true)
        await settle()
        #expect(IsomerCoreLocation.snapshot().authorization == .denied)
    }
}

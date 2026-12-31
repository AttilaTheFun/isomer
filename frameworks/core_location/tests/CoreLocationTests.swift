// CoreLocation over a provider the test installs (IsomerCoreLocation): one
// fix, continuous updates shared by two managers, distance filters, the
// authorization prompt, denial, no provider at all, an app's own provider in
// place of the platform's, a request cut short (revoked, or its provider
// replaced), what a replaced provider says, the last location's privacy, and
// managers used off the main thread.

import CoreLocation
import Foundation
import IsomerCoreLocation
import Testing

@MainActor
final class FakeProvider: IsomerLocationProvider {
    var servicesEnabled = true
    var authorization: IsomerLocationAuthorization
    var reducedAccuracy = false
    /// What the managers asked for.
    var started: [IsomerLocationRequest] = []
    var stops = 0
    var oneShots: [IsomerLocationRequest] = []
    var authorizationRequests: [Bool] = []
    /// The answer to the next authorization request.
    var grant: IsomerLocationAuthorization = .authorizedWhenInUse

    init(authorization: IsomerLocationAuthorization) {
        self.authorization = authorization
    }

    /// Updating: started (a start while updating changes the request), not
    /// stopped since.
    private(set) var isUpdating = false

    func requestAuthorization(always: Bool) {
        authorizationRequests.append(always)
        guard authorization == .notDetermined else { return }
        authorization = grant
        IsomerCoreLocation.providerAuthorizationChanged(from: self)
    }

    /// The user (or the system) changes the answer.
    func change(to status: IsomerLocationAuthorization, reduced: Bool? = nil) {
        authorization = status
        if let reduced { reducedAccuracy = reduced }
        IsomerCoreLocation.providerAuthorizationChanged(from: self)
    }

    func report(_ fixes: IsomerLocationFix...) {
        IsomerCoreLocation.providerUpdated(fixes, from: self)
    }

    func fail(_ failure: IsomerLocationFailure) {
        IsomerCoreLocation.providerFailed(failure, from: self)
    }

    func startUpdates(_ request: IsomerLocationRequest) {
        started.append(request)
        isUpdating = true
    }

    func stopUpdates() {
        stops += 1
        isUpdating = false
    }
    func requestLocation(_ request: IsomerLocationRequest) { oneShots.append(request) }
}

final class Recorder: NSObject, CLLocationManagerDelegate {
    var locations: [[CLLocation]] = []
    var errors: [CLError] = []
    var authorizationChanges = 0

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        self.locations.append(locations)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        errors.append(error as! CLError)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationChanges += 1
    }
}

func fix(_ latitude: Double, _ longitude: Double, accuracy: Double = 5, at time: Double = 1_765_000_000) -> IsomerLocationFix {
    IsomerLocationFix(latitude: latitude, longitude: longitude, horizontalAccuracy: accuracy, timestamp: time)
}

/// Lets what was scheduled on the main actor run: a task scheduled there as
/// the managers' are comes after theirs, and each round lets what those
/// scheduled in turn run too. (`Task.yield()` keeps no such order: under load
/// twenty of them could pass before the first of the managers' tasks.)
@MainActor
func settle() async {
    for _ in 0..<20 { await Task { @MainActor in }.value }
}

@MainActor
@Suite(.serialized) struct CoreLocationTests {
    init() {
        IsomerCoreLocation.reset()
    }

    @Test func withNoProviderLocationIsOffAndARequestIsDenied() async {
        let manager = CLLocationManager()
        let recorder = Recorder()
        manager.delegate = recorder
        #expect(!CLLocationManager.locationServicesEnabled())
        #expect(manager.authorizationStatus == .restricted)
        manager.requestLocation()
        await settle()
        #expect(recorder.errors.map(\.code) == [.denied])
        #expect(recorder.locations.isEmpty)
        #expect(manager.location == nil)
    }

    @Test func theDelegateHearsTheAuthorizationOnceTheManagerIsMade() async {
        IsomerCoreLocation.install(FakeProvider(authorization: .authorizedWhenInUse))
        let manager = CLLocationManager()
        let recorder = Recorder()
        manager.delegate = recorder
        await settle()
        #expect(recorder.authorizationChanges == 1)
        #expect(manager.authorizationStatus == .authorizedWhenInUse)
        #expect(manager.accuracyAuthorization == .fullAccuracy)
    }

    @Test func aRequestWaitsForTheUsersAnswerThenGetsOneFix() async throws {
        let provider = FakeProvider(authorization: .notDetermined)
        IsomerCoreLocation.install(provider)
        let manager = CLLocationManager()
        let recorder = Recorder()
        manager.delegate = recorder
        await settle()
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.requestLocation()
        await settle()
        #expect(provider.oneShots.isEmpty, "asked before the user answered")
        manager.requestWhenInUseAuthorization()
        await settle()
        #expect(provider.authorizationRequests == [false])
        #expect(manager.authorizationStatus == .authorizedWhenInUse)
        #expect(provider.oneShots == [IsomerLocationRequest(desiredAccuracy: 100, distanceFilter: kCLDistanceFilterNone)])

        provider.report(fix(48.8566, 2.3522))
        let delivered = try #require(recorder.locations.first?.first)
        #expect(delivered.coordinate.latitude == 48.8566)
        #expect(delivered.horizontalAccuracy == 5)
        #expect(delivered.timestamp == Date(timeIntervalSince1970: 1_765_000_000))
        #expect(manager.location?.coordinate.longitude == 2.3522)

        // Answered once: a later fix isn't this manager's.
        provider.report(fix(48.86, 2.35))
        #expect(recorder.locations.count == 1)
        #expect(!provider.isUpdating)
    }

    @Test func managersShareOneProviderAtTheFinestAccuracyEachWithItsOwnFilter() async {
        let provider = FakeProvider(authorization: .authorizedWhenInUse)
        IsomerCoreLocation.install(provider)
        let coarse = CLLocationManager(), fine = CLLocationManager()
        let coarseRecorder = Recorder(), fineRecorder = Recorder()
        coarse.delegate = coarseRecorder
        fine.delegate = fineRecorder
        coarse.desiredAccuracy = kCLLocationAccuracyKilometer
        coarse.distanceFilter = 1000
        fine.desiredAccuracy = kCLLocationAccuracyBest

        coarse.startUpdatingLocation()
        await settle()
        #expect(provider.started.last == IsomerLocationRequest(desiredAccuracy: 1000, distanceFilter: 1000))
        fine.startUpdatingLocation()
        await settle()
        #expect(provider.started.last == IsomerLocationRequest(desiredAccuracy: kCLLocationAccuracyBest, distanceFilter: kCLDistanceFilterNone))

        // ~111 m apart (a thousandth of a degree of latitude), then ~2.2 km.
        provider.report(fix(51.500, -0.12))
        provider.report(fix(51.501, -0.12))
        provider.report(fix(51.521, -0.12))
        #expect(fineRecorder.locations.count == 3)
        #expect(coarseRecorder.locations.flatMap { $0 }.map(\.coordinate.latitude) == [51.500, 51.521])

        fine.stopUpdatingLocation()
        await settle()
        #expect(provider.started.last == IsomerLocationRequest(desiredAccuracy: 1000, distanceFilter: 1000))
        coarse.stopUpdatingLocation()
        await settle()
        #expect(!provider.isUpdating)
    }

    @Test func deniedUpdatesFailWithDenied() async {
        let provider = FakeProvider(authorization: .denied)
        IsomerCoreLocation.install(provider)
        let manager = CLLocationManager()
        let recorder = Recorder()
        manager.delegate = recorder
        manager.startUpdatingLocation()
        await settle()
        #expect(recorder.errors.map(\.code) == [.denied])
        #expect(provider.started.isEmpty)
    }

    @Test func aUserWhoSaysNoFailsTheWaitingRequest() async {
        let provider = FakeProvider(authorization: .notDetermined)
        provider.grant = .denied
        IsomerCoreLocation.install(provider)
        let manager = CLLocationManager()
        let recorder = Recorder()
        manager.delegate = recorder
        manager.requestLocation()
        await settle()
        manager.requestWhenInUseAuthorization()
        await settle()
        #expect(recorder.errors.map(\.code) == [.denied])
        #expect(provider.oneShots.isEmpty)
    }

    @Test func anAppsOwnProviderTakesThePlatformsPlace() async {
        let platform = FakeProvider(authorization: .authorizedWhenInUse)
        IsomerCoreLocation.platformProvider = { platform }
        let own = FakeProvider(authorization: .authorizedAlways)
        IsomerCoreLocation.install(own)
        let manager = CLLocationManager()
        manager.startUpdatingLocation()
        await settle()
        #expect(own.started.count == 1)
        #expect(platform.started.isEmpty)
        #expect(manager.authorizationStatus == .authorizedAlways)
        manager.stopUpdatingLocation()
    }

    @Test func thePlatformsProviderIsMadeOnceAsTheRuntimeSetsIt() async {
        var made = 0
        let platform = FakeProvider(authorization: .authorizedWhenInUse)
        IsomerCoreLocation.platformProvider = {
            made += 1
            return platform
        }
        #expect(made == 1)
        #expect(IsomerCoreLocation.snapshot().authorization == .authorizedWhenInUse)
        #expect(CLLocationManager.locationServicesEnabled())
        _ = CLLocationManager().authorizationStatus
        #expect(made == 1)
    }

    @Test func anAppsOwnProviderInstalledFirstMeansThePlatformsIsNeverMade() async {
        IsomerCoreLocation.install(FakeProvider(authorization: .authorizedAlways))
        var made = 0
        IsomerCoreLocation.platformProvider = {
            made += 1
            return FakeProvider(authorization: .denied)
        }
        #expect(made == 0)
        #expect(CLLocationManager().authorizationStatus == .authorizedAlways)
    }

    // MARK: A request cut short

    @Test func revokedWhileAFixIsAskedForFailsWithDeniedAndClearsIt() async {
        let provider = FakeProvider(authorization: .authorizedWhenInUse)
        IsomerCoreLocation.install(provider)
        let manager = CLLocationManager()
        let recorder = Recorder()
        manager.delegate = recorder
        manager.requestLocation()
        await settle()
        #expect(provider.oneShots.count == 1)
        provider.change(to: .denied)
        #expect(recorder.errors.map(\.code) == [.denied])
        // Allowed again: a new request reaches the provider (none is left
        // waiting on the one that never came).
        provider.change(to: .authorizedWhenInUse)
        manager.requestLocation()
        await settle()
        #expect(provider.oneShots.count == 2)
        provider.report(fix(1, 2))
        #expect(recorder.locations.count == 1)
    }

    @Test func revokedToNotDeterminedAlsoFailsTheWaitingRequest() async {
        // The web's permission reset to "ask" while a fix was on its way.
        let provider = FakeProvider(authorization: .authorizedWhenInUse)
        IsomerCoreLocation.install(provider)
        let manager = CLLocationManager()
        let recorder = Recorder()
        manager.delegate = recorder
        manager.requestLocation()
        await settle()
        provider.change(to: .notDetermined)
        #expect(recorder.errors.map(\.code) == [.denied])
        provider.change(to: .authorizedWhenInUse)
        manager.requestLocation()
        await settle()
        #expect(provider.oneShots.count == 2)
    }

    @Test func revokedWhileAFixRidesOnAnotherManagersUpdatesFailsIt() async {
        // A one-shot request beside another manager's continuous updates is
        // answered by their next fix: revoked before it comes, it fails too.
        let provider = FakeProvider(authorization: .authorizedWhenInUse)
        IsomerCoreLocation.install(provider)
        let updating = CLLocationManager()
        updating.startUpdatingLocation()
        let asking = CLLocationManager()
        let recorder = Recorder()
        asking.delegate = recorder
        asking.requestLocation()
        await settle()
        #expect(provider.oneShots.isEmpty)
        provider.change(to: .notDetermined)
        #expect(recorder.errors.map(\.code) == [.denied])
        updating.stopUpdatingLocation()
    }

    @Test func aFixRidingOnUpdatesThatStopIsAskedForOnItsOwn() async {
        let provider = FakeProvider(authorization: .authorizedWhenInUse)
        IsomerCoreLocation.install(provider)
        let updating = CLLocationManager()
        updating.startUpdatingLocation()
        let asking = CLLocationManager()
        let recorder = Recorder()
        asking.delegate = recorder
        asking.requestLocation()
        await settle()
        updating.stopUpdatingLocation()
        await settle()
        #expect(provider.oneShots.count == 1)
        provider.report(fix(1, 2))
        #expect(recorder.locations.count == 1)
        #expect(recorder.errors.isEmpty)
    }

    @Test func aProviderReplacedWhileAFixIsAskedForFailsItWithDenied() async {
        let first = FakeProvider(authorization: .authorizedWhenInUse)
        IsomerCoreLocation.install(first)
        let manager = CLLocationManager()
        let recorder = Recorder()
        manager.delegate = recorder
        manager.requestLocation()
        await settle()
        #expect(first.oneShots.count == 1)
        let second = FakeProvider(authorization: .authorizedWhenInUse)
        IsomerCoreLocation.install(second)
        #expect(recorder.errors.map(\.code) == [.denied])
        #expect(second.oneShots.isEmpty)
        manager.requestLocation()
        await settle()
        #expect(second.oneShots.count == 1)
    }

    @Test func aReplacedProviderIsNotHeard() async {
        let old = FakeProvider(authorization: .authorizedWhenInUse)
        IsomerCoreLocation.install(old)
        let manager = CLLocationManager()
        let recorder = Recorder()
        manager.delegate = recorder
        manager.startUpdatingLocation()
        await settle()
        let new = FakeProvider(authorization: .authorizedWhenInUse)
        IsomerCoreLocation.install(new)
        #expect(new.isUpdating, "updates go on with the new provider")
        await settle()
        let changes = recorder.authorizationChanges
        old.report(fix(10, 10))
        old.fail(.denied)
        old.change(to: .denied)
        #expect(recorder.locations.isEmpty)
        #expect(recorder.errors.isEmpty)
        #expect(recorder.authorizationChanges == changes)
        #expect(manager.location == nil)
        #expect(new.isUpdating)
        new.report(fix(20, 20))
        #expect(recorder.locations.flatMap { $0 }.map(\.coordinate.latitude) == [20])
        manager.stopUpdatingLocation()
    }

    // MARK: The last location

    @Test func theLastLocationGoesWhenAccessIsDeniedOrRestricted() async {
        for status in [IsomerLocationAuthorization.denied, .restricted] {
            IsomerCoreLocation.reset()
            let provider = FakeProvider(authorization: .authorizedWhenInUse)
            IsomerCoreLocation.install(provider)
            let manager = CLLocationManager()
            manager.requestLocation()
            await settle()
            provider.report(fix(48.8566, 2.3522))
            #expect(manager.location != nil)
            provider.change(to: status)
            #expect(manager.location == nil, "kept after \(status)")
            #expect(IsomerCoreLocation.snapshot().lastFix == nil)
        }
    }

    @Test func aPreciseLastLocationGoesWhenOnlyAnApproximateOneIsAllowed() async {
        let provider = FakeProvider(authorization: .authorizedWhenInUse)
        IsomerCoreLocation.install(provider)
        let manager = CLLocationManager()
        manager.requestLocation()
        await settle()
        provider.report(fix(48.8566, 2.3522))
        provider.change(to: .authorizedWhenInUse, reduced: true)
        #expect(manager.accuracyAuthorization == .reducedAccuracy)
        #expect(manager.location == nil)
        // An approximate fix had while reduced stays through a later change.
        manager.requestLocation()
        await settle()
        provider.report(fix(48.86, 2.35, accuracy: 3000))
        provider.change(to: .authorizedWhenInUse)
        #expect(manager.location?.horizontalAccuracy == 3000)
    }

    // MARK: Off the main thread

    @Test func aManagerUsedOffTheMainThreadReadsAndHopsWithoutTrapping() async throws {
        let provider = FakeProvider(authorization: .authorizedWhenInUse)
        IsomerCoreLocation.install(provider)
        let primer = CLLocationManager()
        primer.requestLocation()
        await settle()
        provider.report(fix(48.8566, 2.3522))

        struct Read: Sendable {
            var enabled: Bool
            var status: Int32
            var reduced: Bool
            var latitude: Double?
        }
        // A thread of its own, not the main one (nor a task's).
        let read: Read = await withCheckedContinuation { done in
            let thread = Thread {
                precondition(!Thread.isMainThread)
                let manager = CLLocationManager()
                manager.desiredAccuracy = kCLLocationAccuracyKilometer
                let read = Read(
                    enabled: CLLocationManager.locationServicesEnabled(),
                    status: manager.authorizationStatus.rawValue,
                    reduced: manager.accuracyAuthorization == .reducedAccuracy,
                    latitude: manager.location?.coordinate.latitude)
                manager.requestLocation()
                manager.startUpdatingLocation()
                done.resume(returning: read)
                // Kept until the hops have run.
                Thread.sleep(forTimeInterval: 0.5)
                withExtendedLifetime(manager) {}
            }
            thread.start()
        }
        #expect(read.enabled)
        #expect(read.status == CLAuthorizationStatus.authorizedWhenInUse.rawValue)
        #expect(!read.reduced)
        #expect(read.latitude == 48.8566)
        // What it asked for reached the provider, on the main thread.
        await settle()
        #expect(provider.started.last == IsomerLocationRequest(desiredAccuracy: 1000, distanceFilter: kCLDistanceFilterNone))
    }

    @Test func distanceIsAlongTheEarthsSurface() {
        let paris = CLLocation(latitude: 48.8566, longitude: 2.3522)
        let london = CLLocation(latitude: 51.5074, longitude: -0.1278)
        // 343.5 km on the WGS 84 ellipsoid.
        #expect(abs(paris.distance(from: london) - 343_500) < 1_500)
        #expect(paris.distance(from: paris) == 0)
    }
}

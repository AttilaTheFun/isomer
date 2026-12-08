// CoreLocation over a provider the test installs (IsomerCoreLocation): one
// fix, continuous updates shared by two managers, distance filters, the
// authorization prompt, denial, no provider at all, and an app's own
// provider in place of the platform's.

import CoreLocation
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

    var isUpdating: Bool { started.count > stops }

    func requestAuthorization(always: Bool) {
        authorizationRequests.append(always)
        guard authorization == .notDetermined else { return }
        authorization = grant
        IsomerCoreLocation.providerAuthorizationChanged()
    }

    func startUpdates(_ request: IsomerLocationRequest) { started.append(request) }
    func stopUpdates() { stops += 1 }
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

/// Lets what was scheduled on the main actor run.
@MainActor
func settle() async {
    for _ in 0..<20 { await Task.yield() }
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
        #expect(provider.oneShots.isEmpty, "asked before the user answered")
        manager.requestWhenInUseAuthorization()
        #expect(provider.authorizationRequests == [false])
        #expect(manager.authorizationStatus == .authorizedWhenInUse)
        #expect(provider.oneShots == [IsomerLocationRequest(desiredAccuracy: 100, distanceFilter: kCLDistanceFilterNone)])

        IsomerCoreLocation.providerUpdated([fix(48.8566, 2.3522)])
        let delivered = try #require(recorder.locations.first?.first)
        #expect(delivered.coordinate.latitude == 48.8566)
        #expect(delivered.horizontalAccuracy == 5)
        #expect(delivered.timestamp == Date(timeIntervalSince1970: 1_765_000_000))
        #expect(manager.location?.coordinate.longitude == 2.3522)

        // Answered once: a later fix isn't this manager's.
        IsomerCoreLocation.providerUpdated([fix(48.86, 2.35)])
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
        #expect(provider.started.last == IsomerLocationRequest(desiredAccuracy: 1000, distanceFilter: 1000))
        fine.startUpdatingLocation()
        #expect(provider.started.last == IsomerLocationRequest(desiredAccuracy: kCLLocationAccuracyBest, distanceFilter: kCLDistanceFilterNone))

        // ~111 m apart (a thousandth of a degree of latitude), then ~2.2 km.
        IsomerCoreLocation.providerUpdated([fix(51.500, -0.12)])
        IsomerCoreLocation.providerUpdated([fix(51.501, -0.12)])
        IsomerCoreLocation.providerUpdated([fix(51.521, -0.12)])
        #expect(fineRecorder.locations.count == 3)
        #expect(coarseRecorder.locations.flatMap { $0 }.map(\.coordinate.latitude) == [51.500, 51.521])

        fine.stopUpdatingLocation()
        #expect(provider.started.last == IsomerLocationRequest(desiredAccuracy: 1000, distanceFilter: 1000))
        coarse.stopUpdatingLocation()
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
        manager.requestWhenInUseAuthorization()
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
        #expect(own.started.count == 1)
        #expect(platform.started.isEmpty)
        #expect(manager.authorizationStatus == .authorizedAlways)
        manager.stopUpdatingLocation()
    }

    @Test func thePlatformsProviderIsMadeWhenFirstNeeded() async {
        var made = 0
        let platform = FakeProvider(authorization: .authorizedWhenInUse)
        IsomerCoreLocation.platformProvider = {
            made += 1
            return platform
        }
        #expect(made == 0)
        #expect(CLLocationManager.locationServicesEnabled())
        #expect(made == 1)
        _ = CLLocationManager().authorizationStatus
        #expect(made == 1)
    }

    @Test func distanceIsAlongTheEarthsSurface() {
        let paris = CLLocation(latitude: 48.8566, longitude: 2.3522)
        let london = CLLocation(latitude: 51.5074, longitude: -0.1278)
        // 343.5 km on the WGS 84 ellipsoid.
        #expect(abs(paris.distance(from: london) - 343_500) < 1_500)
        #expect(paris.distance(from: paris) == 0)
    }

    @Test func coordinates() {
        #expect(CLLocationCoordinate2DIsValid(CLLocationCoordinate2DMake(90, -180)))
        #expect(!CLLocationCoordinate2DIsValid(kCLLocationCoordinate2DInvalid))
        #expect(!CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: 91, longitude: 0)))
    }
}

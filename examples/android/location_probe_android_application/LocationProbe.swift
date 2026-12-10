// CoreLocation on Android, from the app's side: the authorization, the
// permission prompt, and one location, shown on screen (never logged). The
// check (BUILD.bazel) grants the permission, sets the emulator's location
// through a test provider and reads the screen.

import CoreLocation
import SwiftUI

@main
struct LocationProbeApp: App {
    var body: some Scene {
        WindowGroup { ProbeView() }
    }
}

/// The manager's delegate, handing what it hears to the view.
final class ProbeDelegate: NSObject, CLLocationManagerDelegate {
    var onAuthorization: (CLAuthorizationStatus) -> Void = { _ in }
    var onLocation: (CLLocation) -> Void = { _ in }
    var onError: (CLError) -> Void = { _ in }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        onAuthorization(manager.authorizationStatus)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let last = locations.last { onLocation(last) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        onError(error as? CLError ?? CLError(.locationUnknown))
    }
}

struct ProbeView: View {
    @State private var manager = CLLocationManager()
    @State private var delegate = ProbeDelegate()
    @State private var authorization = "authorization: …"
    @State private var result = "location: none yet"

    var body: some View {
        VStack(spacing: 16) {
            Text(authorization)
            Text(result)
            Button("Allow location") { manager.requestWhenInUseAuthorization() }
            Button("Locate") {
                result = "location: asking"
                manager.desiredAccuracy = kCLLocationAccuracyBest
                manager.requestLocation()
            }
        }
        .padding()
        .onAppear {
            delegate.onAuthorization = { status in authorization = "authorization: \(name(status))" }
            delegate.onLocation = { location in
                let lat = (location.coordinate.latitude * 10_000).rounded() / 10_000
                let lon = (location.coordinate.longitude * 10_000).rounded() / 10_000
                result = "location: \(lat), \(lon)"
            }
            delegate.onError = { error in result = "location failed: \(error.code)" }
            manager.delegate = delegate
        }
    }

    private func name(_ status: CLAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "notDetermined"
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .authorizedAlways: return "authorizedAlways"
        case .authorizedWhenInUse: return "authorizedWhenInUse"
        @unknown default: return "unknown"
        }
    }
}

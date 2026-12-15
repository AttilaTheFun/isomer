// CoreLocation in a browser, from the app's side: the authorization, then one
// fix, compared here with the location the check sets (browser_check
// --geolocation). It prints "location-check:" lines saying ok or FAIL and
// never a coordinate; the page shows "location-check: done" when it has an
// answer.

import CoreLocation
import SwiftUI

/// The location the check gives Chrome (BUILD.bazel).
let expected = CLLocation(latitude: 37.422, longitude: -122.0841)

@main
struct LocationCheckApp: App {
    var body: some Scene {
        WindowGroup { CheckView() }
    }
}

final class CheckDelegate: NSObject, CLLocationManagerDelegate {
    var onDone: (String) -> Void = { _ in }
    private var asked = false

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .notDetermined:
            print("location-check: ok not determined at first")
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            guard !asked else { return }
            asked = true
            print("location-check: ok authorized")
            manager.requestLocation()
        case .denied, .restricted:
            print("location-check: denied")
            onDone("denied")
        @unknown default:
            onDone("unknown status")
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        let off = location.distance(from: expected)
        if off < 2 {
            print("location-check: ok the fix is the location set, within 2 m")
            onDone("ok")
        } else {
            print("location-check: FAIL the fix is \(Int(off)) m from the location set")
            onDone("FAIL")
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        let code = (error as? CLError)?.code
        print("location-check: failed \(code.map { "\($0)" } ?? "\(error)")")
        onDone(code == .denied ? "denied" : "failed")
    }
}

struct CheckView: View {
    @State private var manager = CLLocationManager()
    @State private var delegate = CheckDelegate()
    @State private var status = "location-check: waiting"

    var body: some View {
        Text(status)
            .padding()
            .onAppear {
                delegate.onDone = { result in status = "location-check: done \(result)" }
                manager.desiredAccuracy = kCLLocationAccuracyBest
                manager.delegate = delegate
            }
    }
}

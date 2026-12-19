// An app that shows places but never asks where the device is: it declares
// no location permission (its isomer_android_app sets no `location`), and
// links CoreLocation coordinates and MapKit camera values through the SDK.
import MapKit
import SwiftUI
import ThirdPartyCoordinates

@main
struct PlacesApp: App {
    let lisbon = Place(name: "Lisbon", latitude: 38.72, longitude: -9.14)
    let porto = Place(name: "Porto", latitude: 41.15, longitude: -8.61)

    var region: MKCoordinateRegion {
        MKCoordinateRegion(center: lisbon.coordinate,
                           span: MKCoordinateSpan(latitudeDelta: 6, longitudeDelta: 3))
    }

    var camera: MapCamera {
        MapCamera(centerCoordinate: region.center, distance: 5000)
    }

    var body: some Scene {
        WindowGroup {
            Text("\(lisbon.name) to \(porto.name): \(Int(lisbon.distance(to: porto) / 1000)) km (center latitude \(camera.centerCoordinate.latitude))")
        }
    }
}

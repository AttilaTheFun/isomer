// The Android and wasm toolchains supply both modules and their overlay.
// This library has no declared dependencies.
import MapKit
import SwiftUI

func cameraForRegion(_ region: MKCoordinateRegion) -> MapCamera {
    MapCamera(centerCoordinate: region.center, distance: 5000)
}

@MainActor
func mapForRegion(_ region: MKCoordinateRegion) -> some View {
    Map(position: .constant(.region(region)), interactionModes: [.pan, .zoom])
}

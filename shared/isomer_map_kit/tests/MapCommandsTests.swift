import IsomerPortableMapKit
import SwiftUI
import Testing

@MainActor private final class AnApp {
    var camera = MapCamera(latitude: 37.8, longitude: -122.43, zoom: 11.5)
    var tapped: [String] = []
    var view: MapHostView {
        MapHostView(camera: Binding(get: { self.camera }, set: { self.camera = $0 }), onAnnotationTap: { self.tapped.append($0) })
    }
}

@MainActor @Test func aHostsOwnMapMovesTheCamera() {
    let state = AnApp()
    let moved = MapCamera(latitude: 1.25, longitude: -2.5, zoom: 7.125, bearing: 30, tilt: 0.1)
    state.view.onValueChanged("camera:1.25,-2.5,7.125,30.0,0.1")
    #expect(state.camera == moved)
    // The host knows its own move by this value.
    #expect(state.view.value == "1.25,-2.5,7.125,30.0,0.1")
    for bad in ["camera:", "camera:1,2,3,4", "camera:1,2,3,4,nan", "camera:1,2,3,4,x", "elsewhere:1,2,3,4,5"] {
        state.view.onValueChanged(bad)
        #expect(state.camera == moved, "\(bad)")
    }
}

@MainActor @Test func aHostsOwnMapSaysWhichMarkerWasTapped() {
    let state = AnApp()
    let before = state.camera
    state.view.onValueChanged("tap:pan:1,2")
    #expect(state.tapped == ["pan:1,2"])
    #expect(state.camera == before)
}

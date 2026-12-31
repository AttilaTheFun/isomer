// The map a feature on Isomer's own SwiftUI shows on an Apple host: its tree
// carries a "map" host view (shared/isomer_map_kit, frameworks/map_kit), and
// the host shows this module's `Map` for it, as an app on Apple's SwiftUI
// does (IsomerTree's IsomerTreeView).

#if canImport(SwiftMap)
import SwiftMap
#endif
import SwiftUI

package struct HostMap: View {
    /// Whether a map engine is linked (//shared:map_engine_apple); without
    /// one the feature shows its own placeholder.
    package static var isDrawn: Bool {
        #if canImport(SwiftMap)
        true
        #else
        false
        #endif
    }

    /// "latitude,longitude,zoom,bearing,tilt", the feature's camera.
    private let value: String
    private let annotations: String
    private let polygons: String
    private let polylines: String
    /// "camera:<value>" as the map is moved, "tap:<id>" for a marker.
    private let send: (String) -> Void

    @State private var camera: MapCamera
    /// Moves the feature hasn't answered yet: its camera is a moment behind
    /// a finger's, and must not pull the map back.
    @State private var sent: [String] = []

    package init(value: String, parameters: (String) -> String?, send: @escaping (String) -> Void) {
        self.value = value
        annotations = parameters("annotations") ?? ""
        polygons = parameters("polygons") ?? ""
        polylines = parameters("polylines") ?? ""
        self.send = send
        _camera = State(initialValue: MapCamera(hostValue: value) ?? MapCamera(latitude: 0, longitude: 0, zoom: 1))
    }

    package var body: some View {
        #if canImport(SwiftMap)
        Map(
            camera: Binding(get: { camera }, set: { moved in
                camera = moved
                // The map answers with its own rounding of the camera it is
                // given: that is no move, and the feature hears of none.
                guard let known = MapCamera(hostValue: sent.last ?? value), !moved.isSame(as: known) else { return }
                sent.append(moved.hostValue)
                send("camera:" + moved.hostValue)
            }),
            annotations: MapOverlaySpec.parseAnnotations(annotations).map(MapAnnotation.init(engineAnnotation:)),
            polygons: MapOverlaySpec.parsePolygons(polygons).map(MapPolygon.init(enginePolygon:)),
            polylines: MapOverlaySpec.parsePolylines(polylines).map(MapPolyline.init(enginePolyline:)),
            onAnnotationTap: { send("tap:" + $0.id) }
        )
        .onChange(of: value) { _, now in
            if let answered = sent.lastIndex(of: now) {
                sent.removeFirst(answered + 1)
            } else if let feature = MapCamera(hostValue: now) {
                sent = []
                camera = feature
            }
        }
        // A move the feature didn't take (its bounds, or no zooming) sends
        // no new value: the map goes back to the feature's when it rests.
        .task(id: [value, camera.hostValue]) {
            guard let feature = MapCamera(hostValue: value), !camera.isSame(as: feature),
                  (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            sent = []
            camera = feature
        }
        #endif
    }
}

extension MapCamera {
    /// The same but for rounding: a hundredth of a point at the closest zoom.
    func isSame(as other: MapCamera) -> Bool {
        abs(latitude - other.latitude) < 1e-8 && abs(longitude - other.longitude) < 1e-8
            && abs(zoom - other.zoom) < 1e-6 && abs(bearing - other.bearing) < 1e-6 && abs(tilt - other.tilt) < 1e-6
    }

    var hostValue: String { "\(latitude),\(longitude),\(zoom),\(bearing),\(tilt)" }

    init?(hostValue: String) {
        let numbers = hostValue.split(separator: ",").compactMap { Double($0) }
        guard numbers.count == 5, numbers.allSatisfy(\.isFinite) else { return nil }
        self.init(latitude: numbers[0], longitude: numbers[1], zoom: numbers[2], bearing: numbers[3], tilt: numbers[4])
    }
}

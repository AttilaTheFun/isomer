#if canImport(Darwin)
import MapKit
import SwiftUI
#else
import _MapKit_SwiftUI
#endif
import Testing

@Test func mapKitExposesCoreLocationCoordinates() {
    let region = regionFromMapKitImport()
    #expect(region.center.latitude == 37.8)
    #expect(region.center.longitude == -122.43)
}

@available(iOS 17, macOS 14, tvOS 17, watchOS 10, *)
@Test func cameraPositionKeepsItsFraming() throws {
    let center = CLLocationCoordinate2D(latitude: 37.8, longitude: -122.43)
    var camera = MapCamera(centerCoordinate: center, distance: 5000)
    #expect(camera.heading == 0)
    #expect(camera.pitch == 0)
    let original = MapCameraPosition.camera(camera)
    camera.heading = 42
    camera.pitch = 17
    #expect(original != .camera(camera))
    #expect(original.camera?.heading == 0)
    #expect(original.region == nil)
    #expect(!original.positionedByUser)
    let moved = try #require(MapCameraPosition.camera(camera).camera)
    #expect(moved == camera)
    #expect(moved.centerCoordinate.longitude == -122.43)
}

@available(iOS 17, macOS 14, tvOS 17, watchOS 10, *)
@Test func regionPositionPreservesSpan() throws {
    var region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: -12, longitude: 179.9),
        span: MKCoordinateSpan(latitudeDelta: 0.25, longitudeDelta: 1.5))
    let position = MapCameraPosition.region(region)
    #expect(position == .region(region))
    #expect(position != .automatic)
    #expect(position.camera == nil)
    #expect(MapCameraPosition.automatic.region == nil)
    let result = try #require(position.region)
    #expect(result.center.longitude == 179.9)
    #expect(result.span.latitudeDelta == 0.25)
    #expect(result.span.longitudeDelta == 1.5)
    region.span.longitudeDelta = 2
    #expect(position != .region(region))
}

@available(iOS 17, macOS 14, tvOS 17, watchOS 10, *)
@MainActor @Test func mapAcceptsCameraBindings() {
    let bounds = MapCameraBounds(minimumDistance: 500, maximumDistance: 5000)
    _ = Map(position: .constant(.automatic), bounds: bounds, interactionModes: [.pan, .zoom])
    _ = Map(initialPosition: .automatic, interactionModes: [])
    _ = Map()
}

#if !canImport(Darwin)
@Test func regionFitsAndZoomKeepsItsAnchor() throws {
    let viewport = MapViewport(width: 512, height: 256)
    let position = MapCameraPosition.region(MKCoordinateRegion(
        center: .init(latitude: 0, longitude: 0),
        span: .init(latitudeDelta: 1, longitudeDelta: 90)))
    // 90 degrees across 512 points puts the whole world at 2048 points.
    let fields = viewport.value(position).split(separator: ",").compactMap { Double($0) }
    #expect(fields == [0, 0, 3, 0, 0])
    let next = try #require(viewport.applying("zoom:100,512,128,512,256", to: position, modes: .all))
    #expect(next.positionedByUser)
    let camera = try #require(next.camera)
    #expect(abs(camera.centerCoordinate.longitude - 22.5) < 1e-9)
    #expect(abs(camera.distance * 2 - viewport.resolve(position).distance) < 1e-6)
    let back = try #require(viewport.applying("zoom:-100,512,128,512,256", to: next, modes: .zoom))
    let restored = try #require(back.camera)
    #expect(abs(restored.centerCoordinate.longitude) < 1e-9)
}

@Test func aHostsOwnMapMovesTheCameraAsFarAsItsModesAllow() throws {
    let viewport = MapViewport(width: 512, height: 256, bounds: .init(minimumDistance: 5000))
    let position = MapCameraPosition.camera(.init(centerCoordinate: .init(latitude: 10, longitude: 20), distance: 50000))
    let level = try #require(viewport.value(position).split(separator: ",").compactMap { Double($0) }.dropFirst(2).first)
    let moved = try #require(viewport.applying("camera:11,21,\(level + 1),30,40", to: position, modes: .all))
    #expect(moved.positionedByUser)
    let values = viewport.value(moved).split(separator: ",").compactMap { Double($0) }
    // Turning and tilting are no modes of this map's.
    #expect(zip(values, [11, 21, level + 1, 0, 0]).allSatisfy { abs($0 - $1) < 1e-9 }, "\(values)")
    let panned = try #require(viewport.applying("camera:11,21,\(level + 1),0,0", to: position, modes: .pan))
    #expect(abs(try #require(Double(viewport.value(panned).split(separator: ",")[2])) - level) < 1e-9)
    #expect(viewport.applying("camera:11,21,\(level),0,0", to: position, modes: .zoom) == nil)
    #expect(viewport.applying("camera:11,21,\(level),0,0", to: position, modes: []) == nil)
    let near = try #require(viewport.applying("camera:10,20,19,0,0", to: position, modes: .all))
    #expect(viewport.resolve(near).distance == 5000)
    #expect(viewport.applying("camera:10,20,19,0,0", to: near, modes: .all) == nil)
    #expect(viewport.applying("camera:10,nan,3,0,0", to: position, modes: .all) == nil)
}

@Test func mapGesturesRespectModesLimitsAndDateline() throws {
    let viewport = MapViewport(width: 512, height: 256, bounds: .init(minimumDistance: 5000))
    let position = MapCameraPosition.camera(.init(centerCoordinate: .init(latitude: 0, longitude: 179.99),
                                                distance: 5000))
    #expect(viewport.applying("pan:1,2", to: position, modes: .zoom) == nil)
    #expect(viewport.applying("zoom:100,256,128,512,256", to: position, modes: .pan) == nil)
    #expect(viewport.applying("zoom:100,256,128,512,256", to: position, modes: .all) == nil)
    #expect(viewport.applying("pan:nan,1", to: position, modes: .all) == nil)
    let moved = try #require(viewport.applying("pan:-200,0", to: position, modes: .pan))
    let camera = try #require(moved.camera)
    #expect(camera.centerCoordinate.longitude < -179)
    #expect(camera.distance >= 5000)
}
#endif

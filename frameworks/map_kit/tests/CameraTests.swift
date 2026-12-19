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

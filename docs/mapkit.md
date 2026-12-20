# MapKit

Apple clients use the SDK. Off Apple, SwiftPM and Bazel share the same
`MapKit` and `_MapKit_SwiftUI` targets. Android and wasm toolchains expose
both modules for compilation. Region and span belong to MapKit. Camera
values belong to the SwiftUI overlay. `import MapKit` also exposes
CoreLocation coordinates. The overlay re-exports MapKit.

On Android and wasm, register `@isomer//frameworks/map_kit:cross_import_overlays`
on each Swift SDK as shown in [the toolchain guide](hermetic_toolchains.md#isomers-frameworks-without-a-dependency-071-the-web-072).
With rules_swift 4.4.0.isomer.5 the two imports below load the camera
types automatically. Importing MapKit alone exposes the region and span.

Linux Bazel clients still depend on `//frameworks/map_kit:overlay` and
import `_MapKit_SwiftUI` explicitly. Enabling the same toolchain setup on
Linux produced duplicate symbols in apps that also link SwiftProtobuf
directly. Standalone SwiftPM clients off Apple also need the explicit
overlay import.

The web and Android SDKs link the overlay and its MapKit dependency.
Camera and region values need no Android location permission. Declare
`location` only when using CoreLocation’s location manager. The
[places app](../examples/isomer/tests/implicit_frameworks/MapApp.swift)
uses MapKit regions without a location declaration or a MapKit dependency
in its build rule.

```swift
import MapKit
import SwiftUI

let center = CLLocationCoordinate2D(latitude: 37.8, longitude: -122.43)
let camera = MapCamera(centerCoordinate: center, distance: 5000)
let position = MapCameraPosition.camera(camera)
```

[MapCamera](https://developer.apple.com/documentation/mapkit/mapcamera)
stores distance in meters and heading and pitch in degrees.
[MapCameraPosition](https://developer.apple.com/documentation/mapkit/mapcameraposition)
preserves the requested framing. A region retains its center and angular
span. It has no explicit camera. Automatic framing has neither. Tile zoom
depends on the viewport and projection, so these values do no tile math.


The [camera tests](../frameworks/map_kit/tests/CameraTests.swift) use the
same public calls with the system and portable framework labels. The Linux
PR test suite runs `//frameworks/map_kit/tests:camera_test`.

## A map with a bound position

```swift
import MapKit
import SwiftUI

struct CityMap: View {
    @State private var position = MapCameraPosition.region(
        MKCoordinateRegion(center: .init(latitude: 38.72, longitude: -9.14),
                           span: .init(latitudeDelta: 0.1, longitudeDelta: 0.1)))

    var body: some View {
        Map(position: $position, bounds: MapCameraBounds(minimumDistance: 500),
            interactionModes: [.pan, .zoom])
    }
}
```

Use [Map](https://developer.apple.com/documentation/mapkit/map) with
`initialPosition:` for a camera the view owns. `Map()` starts with the world
at the tile engine's minimum zoom. A gesture writes a camera with
`positionedByUser` set into a bound position. The view projects the region
into Web Mercator and fits both axes at the proposed size. Camera distance
uses the engine's perspective distance of 1.5 viewport heights. This is an
approximation of Apple's framing. Pitch and heading can be set in code.
The view accepts a scope for source compatibility. Scoped controls and
annotation content are not implemented yet.

Off Apple the view sends the existing map host node to the renderer. Enable
the platform's map engine as in [examples/.bazelrc](../examples/.bazelrc).
The portable view draws “© OpenStreetMap contributors” over the tiles to
meet the map data’s attribution requirement. Keep that credit visible when
adding overlays. Apple’s system Map handles its own attribution.

Hosts without map drawing show an unavailable message. The legacy
`IsomerMapKit.Map(camera:annotations:)` remains available for annotated
maps and zoom-based cameras. Keep the two APIs in separate source files
to avoid ambiguous names.

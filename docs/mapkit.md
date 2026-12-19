# MapKit

This draft is Bazel-only. Apple clients use the SDK. Android and wasm
toolchains supply the MapKit and _MapKit_SwiftUI modules for compilation.
Only region and span belong to MapKit. The camera types live in the SwiftUI
overlay. Until automatic cross-import loading is verified off Apple, import
`_MapKit_SwiftUI` explicitly there. For Linux tests the overlay target is
`//frameworks/map_kit:overlay`.

The web SDK links the overlay. Android currently links it with CoreLocation
in apps that already declare location use. Camera values need no location
fix. Avoid requesting a permission just to display a map. Independent
coordinate linking is still needed for those Android apps.

```swift
import CoreLocation
import MapKit
import SwiftUI
#if !canImport(Darwin)
import _MapKit_SwiftUI
#endif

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

The existing `IsomerMapKit.Map` still takes a zoom-based camera. Keep that
import in views using the existing initializer. The new module does not yet
supply SwiftUI's [Map](https://developer.apple.com/documentation/mapkit/map).
The proposed migration targets a single MapKit interface over SwiftUI, CoreLocation,
CoreGraphics and Metal. Provider selection belongs in those dependencies.

The [camera tests](../frameworks/map_kit/tests/CameraTests.swift) use the
same public calls with the system and portable framework labels. The Linux
PR test suite runs `//frameworks/map_kit/tests:camera_test`.

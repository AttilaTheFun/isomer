# MapKit

Apple clients use the SDK. Off Apple, SwiftPM and Bazel share the same
`MapKit` and `_MapKit_SwiftUI` targets. Android and wasm toolchains expose
both modules for compilation. Region and span belong to MapKit. Camera
values belong to the SwiftUI overlay. `import MapKit` also exposes
CoreLocation coordinates. The overlay re-exports MapKit.

The example below shows the Apple imports. Automatic overlay loading off
Apple still needs verification. The portable camera test imports the
overlay explicitly until the cross-import works.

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

The existing `IsomerMapKit.Map` still takes a zoom-based camera. Keep that
import in views using the existing initializer. The new module does not yet
supply SwiftUI's [Map](https://developer.apple.com/documentation/mapkit/map).
The proposed migration targets a single MapKit interface over SwiftUI, CoreLocation,
CoreGraphics and Metal. Provider selection belongs in those dependencies.

The [camera tests](../frameworks/map_kit/tests/CameraTests.swift) use the
same public calls with the system and portable framework labels. The Linux
PR test suite runs `//frameworks/map_kit/tests:camera_test`.

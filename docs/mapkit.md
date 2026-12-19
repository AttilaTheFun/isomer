# MapKit

Depend on `@isomer//:map_kit` for MapKit and `@isomer//:core_location` for
coordinates. These labels select system frameworks on Apple platforms.
Elsewhere the first subset covers camera and region values. Creating them
requires no location fix, permission prompt or GPU.

```swift
import CoreLocation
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
The migration target is a single MapKit interface over SwiftUI, CoreLocation,
CoreGraphics and Metal. Provider selection belongs in those dependencies.

The [camera tests](../frameworks/map_kit/tests/CameraTests.swift) use the
same public calls with the system and portable framework labels. The Linux
PR test suite runs `//frameworks/map_kit/tests:camera_test`.

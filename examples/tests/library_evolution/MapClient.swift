// An app's own library built for distribution that uses SwiftMap
// (BUILD.bazel's resilient_map): the same settings as Client.swift's,
// against SwiftMap for Android and the web, which
// `--@isomer//:library_evolution` builds resilient too.

public import SwiftMap

public func resilientCamera(_ camera: MapCamera) -> MapCamera {
    camera
}

public func resilientDescription(of coordinate: MapCoordinate) -> String {
    "\(coordinate)"
}

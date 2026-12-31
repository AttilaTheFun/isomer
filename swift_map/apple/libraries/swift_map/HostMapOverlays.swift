/// What a feature's "map" node says is over the map (MapOverlaySpec's
/// grammar), for a host that shows it on this module's view: IsomerMapKit's
/// HostMap. MapOverlaySpec itself is each platform's own: most compile it
/// without a package name.
package enum HostMapOverlays {
    package static func annotations(_ spec: String) -> [MapAnnotation] { MapOverlaySpec.parseAnnotations(spec) }
    package static func polygons(_ spec: String) -> [MapPolygon] { MapOverlaySpec.parsePolygons(spec) }
    package static func polylines(_ spec: String) -> [MapPolyline] { MapOverlaySpec.parsePolylines(spec) }
}

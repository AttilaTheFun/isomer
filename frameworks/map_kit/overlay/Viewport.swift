import Foundation
import MapKit

// SwiftMap's Web Mercator projection uses 256-point tiles and a perspective
// distance of 1.5 viewport heights (swift_map/swift_map/core/Projection.swift).
// Keep metres at the API boundary and fractional tile zoom on the host wire.
package struct MapViewport {
    private let width: Double
    private let height: Double
    private let bounds: MapCameraBounds?
    private static let latitudeLimit = 85.05112877980659

    package init(width: Double, height: Double, bounds: MapCameraBounds? = nil) {
        self.width = max(1, width)
        self.height = max(1, height)
        self.bounds = bounds
    }

    private func latitude(_ value: Double) -> Double {
        min(Self.latitudeLimit, max(-Self.latitudeLimit, value))
    }

    private func mercatorY(_ degrees: Double) -> Double {
        let angle = latitude(degrees) * .pi / 180
        return (1 - asinh(tan(angle)) / .pi) / 2
    }

    private func metresAtZoomZero(_ lat: Double) -> Double {
        2 * .pi * 6_378_137 * cos(latitude(lat) * .pi / 180) * (1.5 * height / 256)
    }

    private func zoom(_ camera: MapCamera) -> Double {
        let level = log2(metresAtZoomZero(camera.centerCoordinate.latitude) / max(0.001, camera.distance))
        return min(19, max(1, level))
    }

    private func clamped(_ camera: MapCamera) -> MapCamera {
        var result = camera
        result.centerCoordinate.latitude = latitude(camera.centerCoordinate.latitude)
        result.pitch = min(60, max(0, camera.pitch))
        result.distance = max(bounds?.minimum ?? 0, min(bounds?.maximum ?? .infinity, camera.distance))
        return result
    }

    package func resolve(_ position: MapCameraPosition) -> MapCamera {
        if let camera = position.camera { return clamped(camera) }
        guard let region = position.region else {
            return clamped(MapCamera(centerCoordinate: .init(latitude: 0, longitude: 0),
                                     distance: metresAtZoomZero(0) / 2))
        }
        let lat = region.center.latitude
        let half = abs(region.span.latitudeDelta) / 2
        let y = mercatorY(lat)
        // At high latitudes the two halves of a geographic span have
        // different projected heights. Fit both without moving the centre.
        let vertical = 2 * max(abs(mercatorY(lat + half) - y), abs(mercatorY(lat - half) - y))
        let horizontal = min(360, abs(region.span.longitudeDelta)) / 360
        let inverseWorld = max(horizontal / width, vertical / height)
        return clamped(MapCamera(centerCoordinate: region.center,
                                 distance: metresAtZoomZero(lat) * max(1 / 524288.0, 256 * inverseWorld)))
    }

    package func value(_ position: MapCameraPosition) -> String {
        let camera = resolve(position)
        let center = camera.centerCoordinate
        return "\(center.latitude),\(center.longitude),\(zoom(camera)),\(camera.heading),\(camera.pitch)"
    }

    package func applying(_ command: String, to position: MapCameraPosition,
                          modes: MapInteractionModes) -> MapCameraPosition? {
        let parts = command.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let fields = parts[1].split(separator: ",", omittingEmptySubsequences: false)
        let values = fields.compactMap { Double($0) }
        guard values.count == fields.count, values.allSatisfy(\.isFinite) else { return nil }
        var camera = resolve(position)
        let oldZoom = zoom(camera)
        let world = 256 * exp2(oldZoom)
        let dx: Double, dy: Double
        switch parts[0] {
        case "camera" where values.count == 5 && !modes.isEmpty:
            // Where a host's own map view was moved to: what `modes` allow
            // of it. A pinch moves the centre too, to keep what is under it.
            let level = modes.contains(.zoom) ? min(19, max(1, values[2])) : oldZoom
            guard modes.contains(.pan) || level != oldZoom else { return nil }
            camera.centerCoordinate = .init(latitude: latitude(values[0]), longitude: values[1])
            camera.distance = metresAtZoomZero(values[0]) / exp2(level)
            let moved = clamped(camera)
            return moved == resolve(position) ? nil : .userCamera(moved)
        case "pan" where modes.contains(.pan) && values.count == 2:
            dx = -values[0]
            dy = -values[1]
        case "zoom" where modes.contains(.zoom) && values.count == 5:
            let level = min(19, max(1, oldZoom + values[0] / 100))
            camera.distance = metresAtZoomZero(camera.centerCoordinate.latitude) / exp2(level)
            camera = clamped(camera)
            let factor = 1 - exp2(oldZoom - zoom(camera))
            guard factor != 0 else { return nil }
            // Invert the same perspective divide as the tile projection.
            let pitch = camera.pitch * .pi / 180
            let y = values[2] - values[4] / 2
            let denominator = cos(pitch) + y * sin(pitch) / (1.5 * height)
            guard denominator > 0 else { return nil }
            dy = factor * y / denominator
            dx = factor * (values[1] - values[3] / 2) * cos(pitch) / denominator
        default:
            return nil
        }
        let angle = camera.heading * .pi / 180
        let c = cos(angle), s = sin(angle)
        let center = camera.centerCoordinate
        let y = min(1, max(0, mercatorY(center.latitude) + (s * dx + c * dy) / world))
        let lat = atan(sinh(Double.pi * (1 - 2 * y))) * 180 / .pi
        var lon = (center.longitude + 360 * (c * dx - s * dy) / world).truncatingRemainder(dividingBy: 360)
        if lon >= 180 { lon -= 360 }
        if lon < -180 { lon += 360 }
        let scale = exp2(zoom(camera))
        camera.centerCoordinate = .init(latitude: lat, longitude: lon)
        camera.distance = metresAtZoomZero(lat) / scale
        return .userCamera(clamped(camera))
    }
}

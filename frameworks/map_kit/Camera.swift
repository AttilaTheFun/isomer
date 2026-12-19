// Camera requests retain their geographic units until the view knows its
// viewport. Tile zoom and projection belong to the renderer.
public import CoreLocation

public struct MKCoordinateSpan: Sendable {
    public var latitudeDelta: CLLocationDegrees
    public var longitudeDelta: CLLocationDegrees

    public init() { self.init(latitudeDelta: 0, longitudeDelta: 0) }

    public init(latitudeDelta: CLLocationDegrees, longitudeDelta: CLLocationDegrees) {
        self.latitudeDelta = latitudeDelta
        self.longitudeDelta = longitudeDelta
    }
}

public struct MKCoordinateRegion: Sendable {
    public var center: CLLocationCoordinate2D
    public var span: MKCoordinateSpan

    public init() { self.init(center: CLLocationCoordinate2D(), span: MKCoordinateSpan()) }

    public init(center: CLLocationCoordinate2D, span: MKCoordinateSpan) {
        self.center = center
        self.span = span
    }
}

private func sameCenter(_ lhs: CLLocationCoordinate2D, _ rhs: CLLocationCoordinate2D) -> Bool {
    lhs.latitude == rhs.latitude && lhs.longitude == rhs.longitude
}

public struct MapCamera: Equatable {
    public var centerCoordinate: CLLocationCoordinate2D
    public var distance: Double
    public var heading: Double
    public var pitch: Double

    public init(centerCoordinate: CLLocationCoordinate2D, distance: Double, heading: Double = 0, pitch: Double = 0) {
        self.centerCoordinate = centerCoordinate
        self.distance = distance
        self.heading = heading
        self.pitch = pitch
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        sameCenter(lhs.centerCoordinate, rhs.centerCoordinate) && lhs.distance == rhs.distance
            && lhs.heading == rhs.heading && lhs.pitch == rhs.pitch
    }
}

public struct MapCameraPosition: Equatable {
    private enum Framing {
        case automatic
        case camera(MapCamera)
        case region(MKCoordinateRegion)
    }

    private let framing: Framing
    private let userPosition: Bool
    public var positionedByUser: Bool { userPosition }

    private init(_ framing: Framing, positionedByUser: Bool = false) {
        self.framing = framing
        self.userPosition = positionedByUser
    }

    public static var automatic: Self { Self(.automatic) }
    public static func camera(_ camera: MapCamera) -> Self { Self(.camera(camera)) }
    public static func region(_ region: MKCoordinateRegion) -> Self { Self(.region(region)) }

    public var camera: MapCamera? {
        guard case let .camera(value) = framing else { return nil }
        return value
    }

    public var region: MKCoordinateRegion? {
        guard case let .region(value) = framing else { return nil }
        return value
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.positionedByUser == rhs.positionedByUser else { return false }
        switch (lhs.framing, rhs.framing) {
        case (.automatic, .automatic): return true
        case let (.camera(a), .camera(b)): return a == b
        case let (.region(a), .region(b)):
            return sameCenter(a.center, b.center) && a.span.latitudeDelta == b.span.latitudeDelta
                && a.span.longitudeDelta == b.span.longitudeDelta
        default: return false
        }
    }
}

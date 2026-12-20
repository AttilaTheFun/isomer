@_exported public import MapKit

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

extension MapCameraPosition {
    static func userCamera(_ value: MapCamera) -> Self {
        Self(.camera(value), positionedByUser: true)
    }
}

public struct MapCameraBounds {
    let minimum: Double?
    let maximum: Double?

    public init(minimumDistance: Double? = nil, maximumDistance: Double? = nil) {
        minimum = minimumDistance
        maximum = maximumDistance
    }
}

public struct MapInteractionModes: OptionSet {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let pan = Self(rawValue: 1)
    public static let zoom = Self(rawValue: 2)
    public static let all: Self = [.pan, .zoom]
}

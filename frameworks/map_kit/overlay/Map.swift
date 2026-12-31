public import IsomerSwiftUICore

// Only the empty-content overloads are available until annotation content
// can be lowered to the tile engine's overlay records.
@MainActor @preconcurrency
public protocol MapContent {
    associatedtype Body: MapContent
}

extension Never: MapContent {}

@MainActor @preconcurrency
public struct EmptyMapContent: MapContent {
    public typealias Body = Never
    public init() {}
}

@MainActor @preconcurrency
public struct MapContentView<SelectionValue: Hashable, Content: MapContent>: View {
    let position: Binding<MapCameraPosition>
    let bounds: MapCameraBounds?
    let modes: MapInteractionModes

    public var body: some View {
        if Renderer.hostRendersMaps {
            GeometryReader { geometry in
                let viewport = MapViewport(width: Double(geometry.size.width),
                                           height: Double(geometry.size.height), bounds: bounds)
                ZStack {
                    HostViewPrimitive(kind: "map", parameters: [
                        "annotations": "", "polygons": "", "polylines": "",
                    ], value: viewport.value(position.wrappedValue)) { command in
                        if let next = viewport.applying(command, to: position.wrappedValue, modes: modes) {
                            position.wrappedValue = next
                        }
                    }
                    if !Renderer.hostMapsNameTheirSource {
                        VStack {
                            Spacer()
                            HStack {
                                Spacer()
                                Text("© OpenStreetMap contributors")
                                    .font(.caption)
                                    .foregroundColor(Color(white: 0.25))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(Color(white: 1, opacity: 0.75))
                                    .cornerRadius(4)
                                    .padding(6)
                            }
                        }
                    }
                }
            }
        } else {
            Text("Map rendering is unavailable on this host")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

@MainActor @preconcurrency
public struct Map<Content: View>: View {
    @_PlainState private var localPosition: MapCameraPosition
    private let externalPosition: Binding<MapCameraPosition>?
    private let bounds: MapCameraBounds?
    private let modes: MapInteractionModes

    public init(position: Binding<MapCameraPosition>, bounds: MapCameraBounds? = nil,
                interactionModes: MapInteractionModes = .all, scope: Namespace.ID? = nil)
        where Content == MapContentView<Never, EmptyMapContent> {
        _localPosition = State(wrappedValue: .automatic)
        externalPosition = position
        self.bounds = bounds
        modes = interactionModes
    }

    public init(initialPosition: MapCameraPosition, bounds: MapCameraBounds? = nil,
                interactionModes: MapInteractionModes = .all, scope: Namespace.ID? = nil)
        where Content == MapContentView<Never, EmptyMapContent> {
        _localPosition = State(wrappedValue: initialPosition)
        externalPosition = nil
        self.bounds = bounds
        modes = interactionModes
    }

    public init(bounds: MapCameraBounds? = nil, interactionModes: MapInteractionModes = .all,
                scope: Namespace.ID? = nil) where Content == MapContentView<Never, EmptyMapContent> {
        self.init(initialPosition: .automatic, bounds: bounds, interactionModes: interactionModes, scope: scope)
    }

    public var body: some View {
        MapContentView<Never, EmptyMapContent>(position: externalPosition ?? $localPosition,
                                               bounds: bounds, modes: modes)
    }
}

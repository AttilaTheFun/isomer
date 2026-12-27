#if os(WASI)
import WASILibc
#endif
import IsomerMetalCanvas
package import IsomerMetalDrawing
package import IsomerSwiftUI

extension MetalRenderer {
    package static func canvas(services: HostBridge, surface id: Int32 = 1, scale: @escaping () -> Double) -> MetalRenderer? {
        guard let surface = MetalFrameSurface(surface: id, scale: scale, retry: services.scheduleRender) else { return nil }
        // Hot guests receive ISO_ through WASI, even if the page has no
        // host_value callback. Keep the same startup setting as native.
        #if os(WASI)
        let style = getenv("ISO_COMPONENT_STYLE").flatMap { ComponentStyle(rawValue: String(cString: $0)) }
        #else
        let style: ComponentStyle? = nil
        #endif
        return MetalRenderer(services: services, surface: surface, componentStyle: style)
    }
}

#if canImport(SwiftMap)
import IsomerMetalWeb
import Metal

extension MetalRenderer {
    // The DOM map's page canvas belongs to one device. Reuse its tile
    // state while that device lives. Only a new draw can create another.
    @MainActor private static var mapSurface: (
        device: ObjectIdentifier, renderer: MetalRenderer, observation: WebMetalDeviceObservation
    )?

    @MainActor
    package static func mapCanvas(services: HostBridge, scale: @escaping () -> Double) -> MetalRenderer? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let id = ObjectIdentifier(device)
        if let cached = mapSurface, cached.device == id { return cached.renderer }
        guard let renderer = canvas(services: services, scale: scale) else { return nil }
        let observation = WebMetalDeviceObservation(device: device) { _ in
            // A completion can reenter and install a replacement first.
            if mapSurface?.device == id { mapSurface = nil }
        }
        // Loss during setup can also notify the observer synchronously.
        guard let observation, MTLCreateSystemDefaultDevice() === device else { return nil }
        mapSurface = (id, renderer, observation)
        return renderer
    }
}
#endif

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

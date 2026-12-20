package import IsomerMetalDrawing
import IsomerMetalWindow
package import IsomerSwiftUI

extension MetalRenderer {
    package static func window(
        services: HostBridge, hwnd: UnsafeMutableRawPointer,
        scale: @escaping () -> Double, size: @escaping () -> (Int, Int)?
    ) -> MetalRenderer? {
        guard let surface = MetalFrameSurface.windows(hwnd: hwnd, scale: scale, size: size) else { return nil }
        return MetalRenderer(services: services, surface: surface)
    }
}

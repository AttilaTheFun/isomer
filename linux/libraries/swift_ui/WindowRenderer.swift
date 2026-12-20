package import IsomerMetalDrawing
package import IsomerSwiftUI

extension MetalRenderer {
    package static func window(
        services: HostBridge, scale: @escaping () -> Double, swap: @escaping () -> Void,
        size: @escaping () -> (width: Int, height: Int)?
    ) -> MetalRenderer? {
        guard let surface = MetalFrameSurface(scale: scale, swap: swap, size: size) else { return nil }
        return MetalRenderer(services: services, surface: surface)
    }
}

import IsomerMetalCanvas
package import IsomerMetalDrawing
package import IsomerSwiftUI

extension MetalRenderer {
    package static func canvas(services: HostBridge, scale: @escaping () -> Double) -> MetalRenderer? {
        guard let surface = MetalFrameSurface(scale: scale) else { return nil }
        return MetalRenderer(services: services, surface: surface)
    }
}

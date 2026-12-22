import IsomerMetalCanvas
package import IsomerMetalDrawing
package import IsomerSwiftUI

extension MetalRenderer {
    package static func canvas(services: HostBridge, surface id: Int32 = 1, scale: @escaping () -> Double) -> MetalRenderer? {
        guard let surface = MetalFrameSurface(surface: id, scale: scale) else { return nil }
        return MetalRenderer(services: services, surface: surface)
    }
}

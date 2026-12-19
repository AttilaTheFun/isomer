package import IsomerSwiftUI

extension MetalRenderer {
    package static func canvas(services: HostBridge, scale: @escaping () -> Double) -> MetalRenderer? {
        guard let surface = WebCanvasSurface(scale: scale) else { return nil }
        return MetalRenderer(services: services, surface: surface)
    }
}

// One canvas, one drawable at a time. The browser connects its Metal executor
// before creating either the full-page renderer or a DOM map surface.
package import IsomerMetalDrawing
import IsomerMetalWeb
import Metal
import QuartzCore

extension MetalFrameSurface {
    package convenience init?(surface: Int32 = 1, scale: @escaping () -> Double = { 1 }) {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let layer = CAMetalLayer(surface: surface)
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        self.init(device: device, scale: scale) {
            guard let drawable = layer.nextDrawable() else { return nil }
            return (drawable, drawable.texture)
        }
    }
}

// One canvas, one drawable at a time. The browser connects its Metal executor
// before creating either the full-page renderer or a DOM map surface.
package import IsomerMetalDrawing
import IsomerMetalWeb
import Metal
import QuartzCore

extension MetalFrameSurface {
    package convenience init?(surface: Int32 = 1, scale: @escaping () -> Double = { 1 },
                              retry: @escaping () -> Void = {}) {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let layer = CAMetalLayer(surface: surface)
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        var retryRequested = false
        self.init(device: device, scale: scale) {
            // The browser retires the current drawable after the task.
            // A second draw (for example a geometry report changing a
            // control) can be the final frame of an otherwise idle page.
            // Try it on the next tick, but never spin on a lost surface.
            guard let drawable = layer.nextDrawable() else {
                if !retryRequested {
                    retryRequested = true
                    retry()
                }
                return nil
            }
            retryRequested = false
            return (drawable, drawable.texture)
        }
    }
}

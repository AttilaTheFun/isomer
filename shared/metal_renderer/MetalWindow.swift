// The host owns the current GLES context, the window and the final swap.
import IsomerMetal
import IsomerMetalGLES
import Metal

extension MetalRenderSurface {
    package convenience init?(
        scale: @escaping () -> Double,
        swap: @escaping () -> Void,
        size: @escaping () -> (width: Int, height: Int)?
    ) {
        guard GLESMetalBackend.isSupported else { return nil }
        GLESSurfaceRegistry.shared.set(1, .window(size: size))
        currentMetalBackend = GLESMetalBackend(surfaces: .registry(.shared))
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        self.init(device: device, scale: scale, swap: swap) {
            guard let drawable = _isomerNextDrawable(device: device, surface: 1, pixelFormat: .bgra8Unorm)
            else { return nil }
            return (drawable, drawable.texture)
        }
    }
}

// SwiftGPU in a window whose GL context the host owns (Linux's SDL2 window,
// Android's EGL surface): the Metal backend's device (swift_gpu/metal) over
// Isomer's Metal on OpenGL ES 3.1. A frame is drawn into a drawable the
// window's size and copied into the window's default framebuffer when it is
// presented; the host swaps the window's buffers after (and may draw over
// the frame first). The counterpart of swift_gpu/wasm's canvas surface.

import IsomerMetal
import IsomerMetalGLES
import Metal

public final class MetalWindowSurface {
    public let device: MetalGPUDevice
    private var drawable: (any MTLDrawable)?

    /// Installs Isomer's Metal on the current GL context (OpenGL ES 3.1),
    /// its surface 1 the context's window of `size()` pixels (in the
    /// process's registry, GLESSurfaceRegistry.shared, beside any others);
    /// nil when the context is older than OpenGL ES 3.1 or there is no
    /// device. Made again for a new context: a new backend, and so a new
    /// Metal device (MTLCreateSystemDefaultDevice's is the backend's).
    public init?(size: @escaping () -> (width: Int, height: Int)?) {
        guard GLESMetalBackend.isSupported else { return nil }
        GLESSurfaceRegistry.shared.set(1, .window(size: size))
        currentMetalBackend = GLESMetalBackend(surfaces: .registry(.shared))
        guard let device = MetalGPUDevice() else { return nil }
        self.device = device
    }

    /// Opens a frame on the window's next drawable, cleared to `clear`.
    public func beginFrame(clear: GPUColor) -> GPURenderPass? {
        guard let next = _isomerNextDrawable(device: device.device, surface: 1, pixelFormat: .bgra8Unorm) else {
            return nil
        }
        drawable = next
        return device.beginFrame(texture: next.texture, clear: clear)
    }

    /// Performs the frame and copies it into the window (once a frame:
    /// later calls do nothing until the next `beginFrame`).
    public func present() {
        guard let drawable else { return }
        device.endFrame(present: drawable)
        self.drawable = nil
    }
}

// The Win32 host owns its HWND and reports physical pixels at acquisition.
// The backend resizes the swapchain on presentation, outside WM_SIZE.
package import IsomerMetalDrawing
import IsomerMetal
import IsomerMetalD3D11
import Metal

extension MetalFrameSurface {
    package static func windows(
        hwnd: UnsafeMutableRawPointer,
        scale: @escaping () -> Double,
        size: @escaping () -> (Int, Int)?
    ) -> MetalFrameSurface? {
        guard let backend = D3D11MetalBackend(window: hwnd, size: size) else { return nil }
        currentMetalBackend = backend
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        return MetalFrameSurface(device: device, scale: scale) {
            guard let drawable = _isomerNextDrawable(device: device, surface: 1, pixelFormat: .bgra8Unorm)
            else { return nil }
            return (drawable, drawable.texture)
        }
    }
}

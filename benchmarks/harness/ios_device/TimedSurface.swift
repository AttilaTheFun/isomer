import Dispatch
package import IsomerMetalDrawing
import Metal

// One offscreen pass per move. Wait for its completion so neither the
// drawable pool nor the display refresh rate caps the measured difference.
final class TimedSurface: MetalRenderSurface {
    let deviceGeneration = 0
    let canDraw = true
    let displayScale: Double
    let pipelines: MetalDrawingPipelines
    private let queue: any MTLCommandQueue
    private let target: any MTLTexture
    private var frame: ((any MTLCommandBuffer), MetalDrawingPass)?
    private(set) var submitted: UInt64 = 0
    private(set) var completed: UInt64 = 0

    init(width: Double, height: Double, scale: Double) {
        displayScale = scale
        let device = MTLCreateSystemDefaultDevice()!
        pipelines = MetalDrawingPipelines(device: device)!
        queue = device.makeCommandQueue()!
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: Int(width * scale), height: Int(height * scale), mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        target = device.makeTexture(descriptor: descriptor)!
    }

    func openPass(width: Double, height: Double) -> MetalDrawingPass? {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        let buffer = queue.makeCommandBuffer()!
        let pass = MetalDrawingPass(pipelines: pipelines,
                                    encoder: buffer.makeRenderCommandEncoder(descriptor: descriptor)!,
                                    targetWidth: target.width, targetHeight: target.height)
        frame = (buffer, pass)
        return pass
    }

    func finishDrawing() {}

    func endFrame() {
        guard let (buffer, pass) = frame else { preconditionFailure("Missing benchmark pass") }
        pass.finishEncoding()
        buffer.commit()
        submitted = DispatchTime.now().uptimeNanoseconds
        buffer.waitUntilCompleted()
        completed = DispatchTime.now().uptimeNanoseconds
        precondition(buffer.status == .completed)
        frame = nil
    }

    func upload(width: Int, height: Int, rgba: [UInt8]) -> (any MTLTexture)? {
        pipelines.makeRGBA8Texture(width: width, height: height, rgba: rgba)
    }

    func discard(_ texture: any MTLTexture) {}
}

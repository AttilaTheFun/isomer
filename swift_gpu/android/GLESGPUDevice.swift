// Transitional adapter for Android hosts while they move to Metal.
import IsomerGLES2Drawing

private final class GLESTexture: GPUTexture {
    let handle: UInt32

    init(id: Int, handle: UInt32, width: Int, height: Int) {
        self.handle = handle
        super.init(id: id, width: width, height: height)
    }
}

public final class GLESGPUDevice: GPUDevice {
    fileprivate var drawing = GLES2Drawing()
    private var nextTextureID = 1

    public init() {}
    public func contextLost() { drawing = GLES2Drawing() }

    public func makeTexture(width: Int, height: Int, rgba: [UInt8]) -> GPUTexture {
        let handle = drawing.makeTexture(width: width, height: height, rgba: rgba)
        defer { nextTextureID += 1 }
        return GLESTexture(id: nextTextureID, handle: handle, width: width, height: height)
    }

    public func destroyTexture(_ texture: GPUTexture) {
        if let texture = texture as? GLESTexture { drawing.destroyTexture(texture.handle) }
    }

    public func renderFrame(
        widthPx: Int,
        heightPx: Int,
        clear: GPUColor,
        _ body: (GPURenderPass) -> Void
    ) {
        body(beginFrame(widthPx: widthPx, heightPx: heightPx, clear: clear))
        endFrame()
    }

    /// Open-ended frame API (GLSurfaceView presents on return from
    /// onDrawFrame, so endFrame only closes the pass).
    public func beginFrame(widthPx: Int, heightPx: Int, clear: GPUColor) -> GPURenderPass {
        drawing.beginFrame(width: Int32(widthPx), height: Int32(heightPx), red: Float(clear.red),
                           green: Float(clear.green), blue: Float(clear.blue), alpha: Float(clear.alpha))
        return GLESRenderPass(device: self)
    }

    public func endFrame() { drawing.clearScissor() }
}

private final class GLESRenderPass: GPURenderPass {
    private let device: GLESGPUDevice
    private var transform: [Float] = [
        1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1,
    ]

    init(device: GLESGPUDevice) {
        self.device = device
    }

    func setTransform(_ matrix: [Double]) {
        transform = matrix.map { Float($0) }
    }

    func drawTextured(vertices: [Float], texture: GPUTexture) {
        guard let texture = texture as? GLESTexture else { return }
        device.drawing.drawTextured(vertices: vertices, texture: texture.handle, transform: transform)
    }

    func drawColor(vertices: [Float]) {
        device.drawing.drawColor(vertices: vertices, transform: transform)
    }

    func drawRects(instances: [Float]) {
        device.drawing.drawRects(vertices: expandRectInstances(instances), transform: transform)
    }

    func setScissor(x: Int, y: Int, width: Int, height: Int) {
        device.drawing.setScissor(x: Int32(x), y: Int32(y), width: Int32(width), height: Int32(height))
    }

    func clearScissor() { device.drawing.clearScissor() }
}

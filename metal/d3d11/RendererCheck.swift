// Exercise the actual Metal API, translator, command writer, decoder and
// native D3D11 calls together on the Windows software device.
import IsomerMetal
import IsomerMetalD3D11
package import IsomerMetalDrawing
import Metal

@main
enum RendererCheck {
    static func main() {
        guard let backend = D3D11MetalBackend(forceWarp: true) else { fatalError("WARP unavailable") }
        currentMetalBackend = backend
        defer { currentMetalBackend = nil }

        // A failed draw after begin must unbind its target, report once and
        // leave the same context usable. Keep the fixture outside device IDs.
        var broken = MetalCommandWriter()
        broken.write(.createTexture(id: 999, type: 2, pixelFormat: 80, width: 4, height: 4,
                                    depth: 1, arrayLength: 1, mipmapLevels: 1, sampleCount: 1, usage: 4))
        let color = MetalColorAttachmentCommand(texture: 999, level: 0, slice: 0, depthPlane: 0,
            load: 2, store: 1, clear: (0, 0, 0, 0), resolveTexture: -1, resolveLevel: 0, resolveSlice: 0)
        let none = MetalDepthStencilAttachmentCommand(texture: -1, level: 0, slice: 0, load: 0, store: 0, clear: 0)
        broken.write(.beginRenderPass(colors: [color], depth: none, stencil: none, width: 4, height: 4))
        broken.write(.draw(primitive: 3, vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0))
        var completions = 0
        backend.perform(broken.bytes) { _ in completions += 1 }
        guard completions == 1, backend.failures == 1 else { fatalError("Failed pass did not complete once") }
        var cleanup = MetalCommandWriter()
        cleanup.write(.destroy(id: 999))
        backend.perform(cleanup.bytes, completion: nil)

        guard let device = MTLCreateSystemDefaultDevice(),
              let pipelines = MetalDrawingPipelines(device: device),
              let blue = pipelines.makeRGBA8Texture(width: 1, height: 1, rgba: [0, 0, 255, 255])
        else { fatalError("Metal setup failed") }

        for _ in 0..<2 {
            let pixels = pipelines.renderOffscreen(width: 32, height: 32,
                clear: MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)) { pass in
                pass.setTransform([0.0625,0,0,0, 0,-0.0625,0,0, 0,0,0,0, -1,1,0,1])
                pass.drawTextured(vertices: [0,0,0,0, 16,0,1,0, 0,16,0,1], texture: blue)
                pass.drawColor(vertices: [16,0,1,0,0,1, 32,0,1,0,0,1, 16,16,1,0,0,1])
                pass.setScissor(x: 0, y: 16, width: 16, height: 16)
                // More than 4 KiB of expanded vertices exercises MTLBuffer
                // alongside both earlier draws' inline setVertexBytes.
                let rect: [Float] = [0,16,32,16,0,0,0,1,0,1,0]
                pass.drawRects(instances: Array(repeating: rect, count: 16).flatMap { $0 })
            }
            guard backend.failures == 1, pixels.count == 32 * 32 * 4 else { fatalError("Readback failed") }
            func expect(_ x: Int, _ y: Int, _ rgba: [UInt8]) {
                let offset = (y * 32 + x) * 4
                let actual = Array(pixels[offset..<(offset + 4)])
                if actual != rgba { fatalError("Pixel (\(x),\(y)) was \(actual), expected \(rgba)") }
            }
            expect(2, 2, [0, 0, 255, 255])
            expect(18, 2, [255, 0, 0, 255])
            expect(8, 24, [0, 255, 0, 255])
            expect(24, 24, [255, 255, 255, 255])
        }
        RendererPixels.check(pipelines)
        guard backend.failures == 1 else { fatalError("Unexpected renderer submission failure") }
        // This WARP device has no window, so acquisition fails. A texture
        // cached later in the same resource prefix must still be readable.
        var lost = MetalCommandWriter()
        lost.write(.acquireDrawable(surface: 1, texture: 998, pixelFormat: 80))
        lost.write(.createTexture(id: 997, type: 2, pixelFormat: 70, width: 1, height: 1,
                                  depth: 1, arrayLength: 1, mipmapLevels: 1, sampleCount: 1, usage: 1))
        let texel: [UInt8] = [13, 47, 83, 255]
        lost.write(.writeTexture(id: 997, level: 0, slice: 0, x: 0, y: 0, z: 0, width: 1, height: 1,
                                 depth: 1, bytesPerRow: 4, bytesPerImage: 4, bytes: texel))
        lost.write(.present(surface: 1, texture: 998))
        backend.perform(lost.bytes, completion: nil)
        guard backend.failures == 2 else { fatalError("Missing drawable failure") }
        var retry = MetalCommandWriter()
        retry.write(.readTexture(id: 997, slice: 0, level: 0))
        var recovered: [UInt8]?
        backend.perform(retry.bytes) { recovered = $0.items.first?.bytes }
        guard backend.failures == 2, recovered == texel else { fatalError("Lost cached texture upload") }
        guard backend.presentedFrames == 0 else { fatalError("Offscreen or failed work counted as presented") }
        print("Direct3D 11 WARP passed MetalRenderer recovery and pixel checks")
    }
}

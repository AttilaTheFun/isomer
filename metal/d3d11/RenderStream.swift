// Decode Metal's renderer subset once, before dispatch to the Windows API.
// The archive of pipeline bindings outlives the shader handles it came from.
import Foundation
package import IsomerMetal

package enum StreamError: Error, Equatable {
    case unsupportedPipeline, unsupportedCommand, invalidPass, missingPipeline
    case unknownShader(Int32), unknownPipeline(Int32), invalidDraw
}

package struct RenderPipeline: Decodable {
    package struct Color: Decodable {
        package let format, srcRGB, dstRGB, opRGB, srcAlpha, dstAlpha, opAlpha, writeMask: Int32
        package let blend: Bool
    }
    package let vertex, fragment: Int32
    package let colors: [Color]
    private let sampleCount, depthFormat, stencilFormat: Int32
    private let alphaToCoverage: Bool
    private struct VertexBuffer: Decodable {}
    private let vertexBuffers: [VertexBuffer]

    fileprivate static func decode(_ text: String) throws -> Self {
        let p = try JSONDecoder().decode(Self.self, from: Data(text.utf8))
        guard p.sampleCount == 1, p.depthFormat == 0, p.stencilFormat == 0,
              !p.alphaToCoverage, p.vertexBuffers.isEmpty, p.colors.count == 1,
              let c = p.colors.first, c.format == 80, c.writeMask == 15,
              !c.blend || (c.opRGB == 0 && c.opAlpha == 0 && c.srcAlpha == 1 &&
                  (c.srcRGB == 1 || c.srcRGB == 4) && c.dstRGB == 5 && c.dstAlpha == 5)
        else { throw StreamError.unsupportedPipeline }
        return p
    }
}

package enum RenderAction {
    case shader(id: Int32, stage: Int32, source: String)
    case pipeline(id: Int32, descriptor: RenderPipeline)
    case bind(D3DRegister, id: Int32, offset: Int32)
    case command(MetalCommand)
}

package final class RenderStream {
    private struct Pipeline {
        let vertex, fragment: ShaderBindings
    }
    private var shaders: [Int32: ShaderBindings] = [:]
    private var pipelines: [Int32: Pipeline] = [:]

    package init() {}

    // Resource commands persist across submissions. An encoder and its
    // argument table cannot escape their pass or a failed submission.
    package func perform(_ bytes: [UInt8], emit: (RenderAction) throws -> Void) throws {
        var reader = MetalCommandReader(bytes)
        var inPass = false
        var active: Pipeline?
        var bindings = RenderBindings()
        var drawableError: (any Error)?
        while let command = try reader.next() {
            // Device.takePending() can put one-time cache uploads after
            // acquisition. Keep the resource prefix if the window vanished,
            // but never start another pass, read back or present this frame.
            if let drawableError {
                switch command {
                case .createShader, .createRenderPipeline, .destroy, .createBuffer, .writeBuffer,
                     .createTexture, .writeTexture, .createSampler: break
                case .acquireDrawable, .writeArena: continue
                default: throw drawableError
                }
            }
            if inPass, try bindings.consume(command) { continue }
            switch command {
            case let .createShader(id, source, reflection) where !inPass:
                let shader = try ShaderBindings(reflectionJSON: reflection)
                try emit(.shader(id: id, stage: shader.stage, source: source))
                shaders[id] = shader
            case let .createRenderPipeline(id, json) where !inPass:
                let p = try RenderPipeline.decode(json)
                guard let vs = shaders[p.vertex], vs.stage == 0 else { throw StreamError.unknownShader(p.vertex) }
                guard let fs = shaders[p.fragment], fs.stage == 1 else { throw StreamError.unknownShader(p.fragment) }
                try emit(.pipeline(id: id, descriptor: p))
                pipelines[id] = Pipeline(vertex: vs, fragment: fs)
            case let .destroy(id) where !inPass:
                try emit(.command(command))
                shaders[id] = nil
                pipelines[id] = nil
            case let .beginRenderPass(colors, depth, stencil, width, height):
                guard !inPass, width > 0, height > 0, colors.count == 1,
                      let color = colors.first, color.texture >= 0, color.level == 0,
                      color.slice == 0, color.depthPlane == 0, color.resolveTexture == -1,
                      (0...2).contains(color.load), (0...1).contains(color.store),
                      depth.texture == -1, stencil.texture == -1 else { throw StreamError.invalidPass }
                try emit(.command(command))
                inPass = true
            case .endEncoding:
                guard inPass else { throw StreamError.invalidPass }
                try emit(.command(command))
                active = nil
                bindings = RenderBindings()
                inPass = false
            case let .setRenderPipeline(id):
                guard inPass else { throw StreamError.invalidPass }
                guard let pipeline = pipelines[id] else { throw StreamError.unknownPipeline(id) }
                try emit(.command(command))
                active = pipeline
            case let .draw(primitive, start, count, instances, base):
                guard inPass else { throw StreamError.invalidPass }
                guard let active else { throw StreamError.missingPipeline }
                guard primitive == 3, start >= 0, count >= 0, instances > 0, base >= 0 else {
                    throw StreamError.invalidDraw
                }
                func bind(_ register: D3DRegister, _ id: Int32, _ offset: Int32) throws {
                    try emit(.bind(register, id: id, offset: offset))
                }
                try bindings.bind(active.vertex, using: bind)
                try bindings.bind(active.fragment, using: bind)
                try emit(.command(command))
            case .setViewport, .setScissor:
                guard inPass else { throw StreamError.invalidPass }
                try emit(.command(command))
            case .acquireDrawable:
                guard !inPass else { throw StreamError.invalidPass }
                do { try emit(.command(command)) }
                catch { drawableError = error }
            case .createBuffer, .writeBuffer, .writeArena, .createTexture, .writeTexture,
                 .createSampler, .present, .readTexture:
                guard !inPass else { throw StreamError.invalidPass }
                try emit(.command(command))
            default:
                throw StreamError.unsupportedCommand
            }
        }
        if let drawableError { throw drawableError }
        guard !inPass else { throw StreamError.invalidPass }
    }
}

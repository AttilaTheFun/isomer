// During migration the standalone map includes these sources directly.
// The UI renderer imports the engine only when the host selects it.
#if !ISOMER_GPU_RENDERER_MODULE || canImport(SwiftMap)
import Metal
#if !ISOMER_MAP_DISTRIBUTION
package import IsomerMetalDrawing
#endif
#if ISOMER_GPU_RENDERER_MODULE
import SwiftMap
#endif

final class MetalMapScene {
    static var clearColor: MTLClearColor {
        MTLClearColor(red: MapBackground.red, green: MapBackground.green, blue: MapBackground.blue, alpha: 1)
    }

    private let pipelines: MetalDrawingPipelines
    private var textures: [String: any MTLTexture] = [:]

    init(pipelines: MetalDrawingPipelines) { self.pipelines = pipelines }

    func setTexture(rgba: [UInt8], width: Int, height: Int, forKey key: String) -> Bool {
        guard let texture = pipelines.makeRGBA8Texture(width: width, height: height, rgba: rgba) else {
            return false
        }
        textures[key] = texture
        return true
    }

    func removeTexture(forKey key: String) { textures[key] = nil }

    func draw(frame: MapFrame, into pass: MetalDrawingPass, transform: ([Double]) -> [Double] = { $0 }) {
        drawMapFrame(frame, textures: textures, setTransform: { pass.setTransform(transform($0)) },
                     drawTextured: pass.drawTextured, drawColor: pass.drawColor)
    }
}
#endif

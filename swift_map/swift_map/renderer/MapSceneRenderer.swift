// The single cross-platform frame renderer: draws MapFrames through
// SwiftGPU on every platform (Metal / OpenGL ES / WebGPU behind one API).
// Owns the tile texture cache the engine's eviction policy drives. This
// file (plus each platform's device setup) is the only place in swift_map
// that imports SwiftGPU.

// canImport: the XCFramework distribution compiles SwiftGPU's sources into
// this module (apple_xcframework forbids transitive swift_library deps).
#if canImport(SwiftGPU)
import SwiftGPU
#endif

public final class MapSceneRenderer {
    /// The map background where no tile has loaded yet (OSM land tone).
    public static let clearColor = GPUColor(red: MapBackground.red, green: MapBackground.green, blue: MapBackground.blue)

    private let device: GPUDevice
    private var textures: [String: GPUTexture] = [:]

    public init(device: GPUDevice) {
        self.device = device
    }

    // MARK: - Texture cache (keys are TileKey.id strings)

    /// Upload a decoded tile (tightly packed straight-alpha RGBA8).
    public func setTexture(rgba: [UInt8], width: Int, height: Int, forKey key: String) {
        if let old = textures[key] {
            device.destroyTexture(old)
        }
        textures[key] = device.makeTexture(width: width, height: height, rgba: rgba)
    }

    public func removeTexture(forKey key: String) {
        if let texture = textures.removeValue(forKey: key) {
            device.destroyTexture(texture)
        }
    }

    public func hasTexture(forKey key: String) -> Bool {
        textures[key] != nil
    }

    /// Drop every handle without destroy calls — for GL-style context loss,
    /// where the native resources died with the old context.
    public func reset() {
        textures.removeAll()
    }

    // MARK: - Drawing

    /// Encode the frame in paint order: tiles, then map-plane overlay
    /// shapes (both under the frame matrix), then billboarded markers
    /// (under the plain screen matrix).
    public func draw(frame: MapFrame, into pass: GPURenderPass) {
        drawMapFrame(frame, textures: textures, setTransform: pass.setTransform,
                     drawTextured: pass.drawTextured, drawColor: pass.drawColor)
    }
}

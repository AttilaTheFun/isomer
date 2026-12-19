// During migration the standalone map includes these sources directly.
// The UI renderer imports the engine only when the host selects it.
// The standalone map and embedded maps share tile UVs, transforms and paint order.
#if !ISOMER_GPU_RENDERER_MODULE || canImport(SwiftMap)
#if ISOMER_GPU_RENDERER_MODULE
import SwiftMap
#endif

func drawMapFrame<Texture>(
    _ frame: MapFrame, textures: [String: Texture],
    setTransform: ([Double]) -> Void,
    drawTextured: ([Float], Texture) -> Void,
    drawColor: ([Float]) -> Void
) {
    setTransform(frame.matrix)

    for quad in frame.quads {
        guard let texture = textures[quad.textureKey] else { continue }
        let x0 = Float(quad.x)
        let y0 = Float(quad.y)
        let x1 = Float(quad.x + quad.size)
        let y1 = Float(quad.y + quad.size)
        let u0 = Float(quad.u)
        let v0 = Float(quad.v)
        let u1 = Float(quad.u + quad.uvSize)
        let v1 = Float(quad.v + quad.uvSize)
        drawTextured([
            x0, y0, u0, v0, x1, y0, u1, v0, x0, y1, u0, v1,
            x1, y0, u1, v0, x1, y1, u1, v1, x0, y1, u0, v1,
        ], texture)
    }

    if !frame.shapeVertices.isEmpty {
        drawColor(frame.shapeVertices.map { Float($0) })
    }
    if !frame.markVertices.isEmpty {
        setTransform(frame.screenMatrix)
        drawColor(frame.markVertices.map { Float($0) })
    }
}
#endif

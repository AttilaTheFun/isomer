package import Metal

package struct GlyphTile {
    package let texture: any MTLTexture
    package let x, y, width, height: Int

    package init(texture: any MTLTexture) {
        self.init(texture, x: 0, y: 0, width: texture.width, height: texture.height)
    }

    package init(_ texture: any MTLTexture, x: Int, y: Int, width: Int, height: Int) {
        self.texture = texture
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// A glyph starts at a snapped origin, so only the far edges can
    /// overflow. Clamp those edges to the scissor in pixels and shorten
    /// the UVs by the same amount. Adjacent labels can then share a draw.
    package func appendQuad(to vertices: inout [Float], left: Double, top: Double,
                            right: Double, bottom: Double, scale: Double) {
        let w = min(Double(width), (right * scale).rounded(.up) - (left * scale).rounded())
        let h = min(Double(height), (bottom * scale).rounded(.up) - (top * scale).rounded())
        guard w > 0, h > 0 else { return }
        let x0 = Float(left), y0 = Float(top), x1 = Float(left + w / scale), y1 = Float(top + h / scale)
        let tw = Float(texture.width), th = Float(texture.height)
        let u0 = Float(x) / tw, v0 = Float(y) / th
        let u1 = (Float(x) + Float(w)) / tw, v1 = (Float(y) + Float(h)) / th
        vertices += [
            x0, y0, u0, v0, x1, y0, u1, v0, x0, y1, u0, v1,
            x1, y0, u1, v0, x1, y1, u1, v1, x0, y1, u0, v1,
        ]
    }

    /// Map the clipped geometry's normalized UVs into the atlas.
    package func remap(_ vertices: inout [Float]) {
        guard x != 0 || y != 0 else { return }
        for index in stride(from: 2, to: vertices.count, by: 4) {
            vertices[index] = (Float(x) + vertices[index] * Float(width)) / Float(texture.width)
            vertices[index + 1] = (Float(y) + vertices[index + 1] * Float(height)) / Float(texture.height)
        }
    }
}

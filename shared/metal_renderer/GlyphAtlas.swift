// A tile can contain a single glyph or an entire shaped run. Packing the
// host's glyphs together preserves ligatures, coloured emoji and joining
// forms, and avoids creating a GPU texture for each word as a line reflows.
package import Metal

package struct GlyphTile {
    package let texture: any MTLTexture
    package let x, y, width, height: Int

    package init(texture: any MTLTexture) {
        self.init(texture, x: 0, y: 0, width: texture.width, height: texture.height)
    }

    fileprivate init(_ texture: any MTLTexture, x: Int, y: Int, width: Int, height: Int) {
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

package final class GlyphAtlas<Key: Hashable> {
    private struct Page {
        let texture: any MTLTexture
        var x = 0
        var y = 0
        var rowHeight = 0
        var lastUse = 0
    }
    private let side: Int
    private let capacity: Int
    private var pages: [Page] = []
    private var tiles: [Key: (page: Int, tile: GlyphTile)] = [:]

    // Four 512² RGBA pages, at most 4 MiB per renderer.
    package init(side: Int = 512, capacity: Int = 4) {
        precondition(side >= 3 && capacity > 0)
        self.side = side
        self.capacity = capacity
    }

    package func lookup(_ key: Key, frame: Int) -> GlyphTile? {
        guard let entry = tiles[key] else { return nil }
        pages[entry.page].lastUse = frame
        return entry.tile
    }

    package func insert(_ key: Key, frame: Int, width: Int, height: Int, rgba: [UInt8],
                        device: any MTLDevice) -> GlyphTile? {
        guard width > 0, height > 0, width <= side - 2, height <= side - 2,
              rgba.count >= width * height * 4 else { return nil }
        if let tile = lookup(key, frame: frame) { return tile }
        let w = width + 2, h = height + 2
        let page: Int
        if let index = pages.firstIndex(where: {
            let y = $0.x + w > side ? $0.y + $0.rowHeight : $0.y
            return y + h <= side
        }) {
            page = index
            if pages[page].x + w > side {
                pages[page].y += pages[page].rowHeight
                pages[page].x = 0
                pages[page].rowHeight = 0
            }
        } else {
            // A retired texture may still be in flight. Allocate a fresh
            // page instead of overwriting pixels referenced by a command.
            let victim = pages.indices.min { pages[$0].lastUse < pages[$1].lastUse }
            if pages.count == capacity, let victim, pages[victim].lastUse == frame { return nil }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: side, height: side, mipmapped: false)
            guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
            if pages.count == capacity, let victim {
                page = victim
                tiles = tiles.filter { $0.value.page != victim }
                pages[page] = Page(texture: texture)
            } else {
                page = pages.count
                pages.append(Page(texture: texture))
            }
        }
        let x = pages[page].x, y = pages[page].y
        let texture = pages[page].texture
        pages[page].x += w
        pages[page].rowHeight = max(pages[page].rowHeight, h)
        pages[page].lastUse = frame

        // Duplicate the outer pixels into a gutter to reproduce clamp-to-edge
        // under linear filtering. Adjacent words never bleed into each other.
        var padded = [UInt8](repeating: 0, count: w * h * 4)
        padded.withUnsafeMutableBytes { output in
            rgba.withUnsafeBytes { input in
                for row in 0..<h {
                    let source = input.baseAddress! + min(height - 1, max(0, row - 1)) * width * 4
                    let dest = output.baseAddress! + row * w * 4
                    dest.copyMemory(from: source, byteCount: 4)
                    (dest + 4).copyMemory(from: source, byteCount: width * 4)
                    (dest + 4 + width * 4).copyMemory(from: source + (width - 1) * 4, byteCount: 4)
                }
            }
            texture.replace(region: MTLRegionMake2D(x, y, w, h), mipmapLevel: 0,
                            withBytes: output.baseAddress!, bytesPerRow: w * 4)
        }
        let tile = GlyphTile(texture, x: x + 1, y: y + 1, width: width, height: height)
        tiles[key] = (page, tile)
        return tile
    }
}

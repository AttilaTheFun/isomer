/// The number of floats per `drawRects` instance.
package let gpuRectInstanceStride = 11

/// Expand `drawRects` instances (stride 11) into stride-12 triangle
/// vertices (6 per rect) every backend feeds its SDF shader:
/// pos(2), local(2), halfSize(2), radius(1), border(1), color(4).
/// Strokes are centered on the edge, so the quad grows by border/2.
package func expandRectInstances(_ instances: [Float], clipped: ((SIMD4<Float>) -> [Float]?)? = nil) -> [Float] {
    var vertices: [Float] = []
    vertices.reserveCapacity((instances.count / gpuRectInstanceStride) * 6 * 12)
    var index = 0
    while index + gpuRectInstanceStride <= instances.count {
        let x = instances[index]
        let y = instances[index + 1]
        let width = instances[index + 2]
        let height = instances[index + 3]
        let radius = instances[index + 4]
        let border = instances[index + 5]
        let red = instances[index + 6]
        let green = instances[index + 7]
        let blue = instances[index + 8]
        let alpha = instances[index + 9]
        index += gpuRectInstanceStride

        let grow = border / 2
        let originX = x - grow
        let originY = y - grow
        let quadWidth = width + grow * 2
        let quadHeight = height + grow * 2
        func append(_ cornerX: Float, _ cornerY: Float) {
            vertices.append(originX + cornerX * quadWidth)
            vertices.append(originY + cornerY * quadHeight)
            vertices.append((cornerX - 0.5) * quadWidth)
            vertices.append((cornerY - 0.5) * quadHeight)
            vertices.append(width / 2)
            vertices.append(height / 2)
            vertices.append(radius)
            vertices.append(border)
            vertices.append(red)
            vertices.append(green)
            vertices.append(blue)
            vertices.append(alpha)
        }
        // An absent clip keeps the ordinary six vertices. An empty
        // intersection emits none. At the new corners the local coordinates
        // still refer to the original fill or stroke.
        if let points = clipped?(SIMD4(originX, originY, quadWidth, quadHeight)) {
            for i in stride(from: 0, to: points.count, by: 4) {
                append(points[i + 2], points[i + 3])
            }
        } else {
            append(0, 0)
            append(1, 0)
            append(0, 1)
            append(1, 0)
            append(1, 1)
            append(0, 1)
        }
    }
    return vertices
}

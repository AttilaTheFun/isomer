/// The number of floats per `drawRects` instance.
package let gpuRectInstanceStride = 11

/// Expand `drawRects` instances (stride 11) into stride-12 triangle
/// vertices (6 per rect) every backend feeds its SDF shader:
/// pos(2), local(2), halfSize(2), radius(1), border(1), color(4).
/// Strokes are centered on the edge, so the quad grows by border/2.
package func expandRectInstances(_ instances: [Float]) -> [Float] {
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
        let corners: [(Float, Float)] = [
            (0, 0), (1, 0), (0, 1),
            (1, 0), (1, 1), (0, 1),
        ]
        for (cornerX, cornerY) in corners {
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
    }
    return vertices
}

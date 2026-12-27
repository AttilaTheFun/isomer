import Foundation
import Isomer
import Metal
import SwiftUI

/// The first thing everyone draws: three corners, a color each, turning.
struct TriangleExample: View {
    @State private var pipeline: (any MTLRenderPipelineState)?
    @State private var failed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        MetalView { frame in
            guard !failed else { return }
            if pipeline == nil {
                do {
                    let library = try frame.device.makeLibrary(source: triangle, options: nil)
                    let pass = MTLRenderPipelineDescriptor()
                    pass.vertexFunction = library.makeFunction(name: "corner")
                    pass.fragmentFunction = library.makeFunction(name: "paint")
                    pass.colorAttachments[0].pixelFormat = frame.texture.pixelFormat
                    pipeline = try frame.device.makeRenderPipelineState(descriptor: pass)
                } catch {
                    failed = true
                    print(error)
                }
            }
            guard let pipeline, let buffer = frame.commandQueue.makeCommandBuffer(),
                  let encoder = buffer.makeRenderCommandEncoder(descriptor: frame.currentRenderPassDescriptor) else { return }

            // A turn every eight seconds, at the view's own proportions.
            let seconds = reduceMotion ? 0 : ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 8)
            var view = SIMD2<Float>(Float(seconds) * .pi / 4, Float(frame.texture.height) / Float(frame.texture.width))
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(&view, length: MemoryLayout.size(ofValue: view), index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            buffer.present(frame.currentDrawable)
            buffer.commit()
        }
        .accessibilityLabel("A turning triangle, red, green and blue at its corners")
    }
}

private let triangle = """
#include <metal_stdlib>
using namespace metal;

struct Corner {
    float4 position [[position]];
    float3 color;
};

vertex Corner corner(uint id [[vertex_id]], constant float2 &view [[buffer(0)]]) {
    float angle = view.x + float(id) * 2.0944;
    float3 colors[3] = { float3(1.0, 0.25, 0.3), float3(0.2, 0.85, 0.5), float3(0.25, 0.45, 1.0) };
    Corner out;
    out.position = float4(0.75 * sin(angle) * min(view.y, 1.0), 0.75 * cos(angle) * min(1.0 / view.y, 1.0), 0, 1);
    out.color = colors[id];
    return out;
}

fragment float4 paint(Corner in [[stage_in]]) {
    return float4(in.color, 1);
}
"""

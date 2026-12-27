import Foundation
import Isomer
import Metal
import SwiftUI

/// A landscape drawn by one fragment shader, on Isomer's Metal.
struct SunsetExample: View {
    var moving = true
    @State private var pipeline: (any MTLRenderPipelineState)?
    @State private var failed = false
    @State private var started: TimeInterval?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        MetalView(maximumDisplayScale: 2) { frame in
            guard moving, !failed else { return }
            if pipeline == nil {
                do {
                    let library = try frame.device.makeLibrary(source: sunset, options: nil)
                    let pass = MTLRenderPipelineDescriptor()
                    pass.vertexFunction = library.makeFunction(name: "screen")
                    pass.fragmentFunction = library.makeFunction(name: "landscape")
                    pass.colorAttachments[0].pixelFormat = frame.texture.pixelFormat
                    pipeline = try frame.device.makeRenderPipelineState(descriptor: pass)
                } catch {
                    failed = true
                    print(error)
                }
            }
            guard let pipeline, let buffer = frame.commandQueue.makeCommandBuffer(),
                  let encoder = buffer.makeRenderCommandEncoder(descriptor: frame.currentRenderPassDescriptor) else { return }

            // From its first frame on: what a page shows before it is that frame.
            let now = ProcessInfo.processInfo.systemUptime
            if started == nil { started = now }
            let seconds = reduceMotion ? 0 : (now - (started ?? now)).truncatingRemainder(dividingBy: 32)
            var sky = SIMD4<Float>(Float(frame.texture.width), Float(frame.texture.height), Float(seconds) * .pi / 16, 0)
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&sky, length: MemoryLayout.size(ofValue: sky), index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            buffer.present(frame.currentDrawable)
            buffer.commit()
        }
        .accessibilityLabel("A setting sun above layers of rolling purple hills")
    }
}

private let sunset = """
#include <metal_stdlib>
using namespace metal;

vertex float4 screen(uint id [[vertex_id]]) {
    float2 p[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
    return float4(p[id], 0, 1);
}

fragment float4 landscape(float4 pixel [[position]], constant float4 &sky [[buffer(0)]]) {
    float2 uv = pixel.xy / sky.xy;
    float sun = length(pixel.xy - sky.xy * float2(0.68, 0.35)) / min(sky.x, sky.y);
    float3 color = mix(float3(0.28, 0.22, 0.70), float3(1, 0.52, 0.42), smoothstep(-0.1, 0.52, uv.y));
    color += float3(0.65, 0.40, 0.12) * exp(-4.5 * sun);
    color = mix(float3(1, 0.98, 0.81), color, smoothstep(0.12, 0.12 + fwidth(sun), sun));

    for (int i = 0; i < 6; i++) {
        float depth = float(i) / 5.0;
        float x = 7.0 * uv.x + 2.4 * float(i) + sky.z;
        float ridge = 0.48 + 0.42 * depth + 0.09 * sin(x) + 0.025 * cos(2.7 * x + 0.3 * sky.z);
        float3 ink = mix(float3(0.85, 0.33, 0.45), float3(0.05, 0.04, 0.19), depth);
        ink += float3(0.08, 0.0, 0.3) * sin(3.14 * depth);
        color = mix(color, ink, smoothstep(0.0, fwidth(uv.y - ridge), uv.y - ridge));
    }
    return float4(color, 1);
}
"""

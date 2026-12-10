// Translates Metal shaders to WGSL and to GLSL ES 3.10 and checks what comes
// out: each case's entry points must translate to both, and the WGSL and the
// GLSL must contain the given lines (the spelling that matters: bindings,
// builtins, conversions). With --print the WGSL is printed;
// tools/metal/validate_wgsl.py feeds that to a browser's WebGPU to compile.
// With --print-glsl the GLSL is, for Khronos' glslangValidator (its binding
// macros defined after the #version line, as the backend defines them).

import IsomerMetal

struct Case {
    var name: String
    var source: String
    /// Entry point → substrings its WGSL must contain.
    var expectations: [String: [String]]
    /// Entry point → substrings its GLSL must contain.
    var glslExpectations: [String: [String]] = [:]
}

struct Failure {
    var source: String
    /// A substring of the error the translator must report.
    var error: String
}

let swiftGPUShaders = """
#include <metal_stdlib>
using namespace metal;

struct TexVSOut {
    float4 position [[position]];
    float2 uv;
};

vertex TexVSOut tex_vs(
    uint vid [[vertex_id]],
    const device float *verts [[buffer(0)]],
    constant float4x4 &transform [[buffer(1)]]
) {
    uint base = vid * 4;
    TexVSOut out;
    out.position = transform * float4(verts[base], verts[base + 1], 0.0, 1.0);
    out.uv = float2(verts[base + 2], verts[base + 3]);
    return out;
}

fragment float4 tex_fs(
    TexVSOut in [[stage_in]],
    texture2d<float> tex [[texture(0)]],
    sampler s [[sampler(0)]]
) {
    return tex.sample(s, in.uv);
}

struct ColorVSOut {
    float4 position [[position]];
    float4 color;
};

vertex ColorVSOut color_vs(
    uint vid [[vertex_id]],
    const device float *verts [[buffer(0)]],
    constant float4x4 &transform [[buffer(1)]]
) {
    uint base = vid * 6;
    ColorVSOut out;
    out.position = transform * float4(verts[base], verts[base + 1], 0.0, 1.0);
    out.color = float4(verts[base + 2], verts[base + 3], verts[base + 4], verts[base + 5]);
    return out;
}

fragment float4 color_fs(ColorVSOut in [[stage_in]]) {
    return in.color;
}

struct RectVSOut {
    float4 position [[position]];
    float2 local;
    float2 halfSize;
    float radius;
    float border;
    float4 color;
};

vertex RectVSOut rect_vs(
    uint vid [[vertex_id]],
    const device float *verts [[buffer(0)]],
    constant float4x4 &transform [[buffer(1)]]
) {
    uint base = vid * 12;
    RectVSOut out;
    out.position = transform * float4(verts[base], verts[base + 1], 0.0, 1.0);
    out.local = float2(verts[base + 2], verts[base + 3]);
    out.halfSize = float2(verts[base + 4], verts[base + 5]);
    out.radius = verts[base + 6];
    out.border = verts[base + 7];
    out.color = float4(verts[base + 8], verts[base + 9], verts[base + 10], verts[base + 11]);
    return out;
}

float sdRoundBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + float2(r);
    return length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

fragment float4 rect_fs(RectVSOut in [[stage_in]]) {
    float r = min(in.radius, min(in.halfSize.x, in.halfSize.y));
    float d = sdRoundBox(in.local, in.halfSize, r);
    float alpha;
    if (in.border > 0.0) {
        alpha = 1.0 - smoothstep(-0.75, 0.75, fabs(d) - in.border * 0.5);
    } else {
        alpha = 1.0 - smoothstep(-0.75, 0.75, d);
    }
    return float4(in.color.rgb, in.color.a * alpha);
}
"""

let cases: [Case] = [
    // An invariant position (preserveInvariance): WGSL's @invariant,
    // GLSL's `invariant gl_Position`, on the vertex function's output.
    Case(name: "invariant position", source: """
        #include <metal_stdlib>
        using namespace metal;
        struct V { float4 position [[position, invariant]]; float2 uv; };
        vertex V iv(uint vid [[vertex_id]]) {
            V out;
            out.position = float4(float(vid), 0, 0, 1);
            out.uv = float2(0);
            return out;
        }
        fragment float4 if_(V in [[stage_in]]) { return float4(in.uv, 0, 1); }
        """, expectations: [
        "iv": ["@builtin(position) @invariant"],
    ], glslExpectations: [
        "iv": ["invariant gl_Position;"],
    ]),
    Case(name: "SwiftGPU", source: swiftGPUShaders, expectations: [
        "tex_vs": [
            "@group(0) @binding(0) var<storage, read> verts: array<f32>;",
            "@group(0) @binding(1) var<storage, read> transform: mat4x4<f32>;",
            "@vertex",
            "@builtin(vertex_index) vid: u32",
            "@builtin(position) position: vec4<f32>,",
            "@location(0) uv: vec2<f32>,",
            "var base: u32 = (vid * 4);",
            "verts[(base + 1)]",
        ],
        "tex_fs": [
            "@group(1) @binding(32) var tex: texture_2d<f32>;",
            "@group(1) @binding(64) var s: sampler;",
            "fn tex_fs(in: TexVSOut) -> @location(0) vec4<f32>",
            "return textureSample(tex, s, in.uv);",
        ],
        "color_fs": ["return in.color;"],
        "rect_fs": [
            "fn sdRoundBox(p: vec2<f32>, b: vec2<f32>, r: f32) -> f32 {",
            "return vec4<f32>(in.color.rgb, (in.color.a * alpha));",
        ],
    ], glslExpectations: [
        "tex_vs": [
            "#version 310 es",
            "layout(std430, binding = ISOMER_BUFFER_V0) readonly buffer _IsomerVBuffer0 { float data[]; } verts;",
            "layout(std430, binding = ISOMER_BUFFER_V1) readonly buffer _IsomerVBuffer1 { mat4 value; } transform;",
            "uint vid = uint(gl_VertexID);",
            "uint base = (vid * 4u);",
            "verts.data[(base + 1u)]",
            "layout(location = 0) out vec2 _isomer_v0;",
            "gl_Position = _isomer_clip(_isomer_r.position);",
            "return vec4(p.x, -p.y, p.z * 2.0 - p.w, p.w);",
        ],
        "tex_fs": [
            "layout(location = 0) in vec2 _isomer_v0;",
            "TexVSOut m_in = TexVSOut(gl_FragCoord, _isomer_v0);",
            "layout(binding = ISOMER_UNIT_F_tex_s) uniform highp sampler2D _isomer_tex_s;",
            "_isomer_color0 = texture(_isomer_tex_s, m_in.uv);",
        ],
        "rect_fs": [
            "float sdRoundBox(vec2 p, vec2 b, float r) {",
            "_isomer_color0 = vec4(m_in.color.rgb, (m_in.color.a * alpha));",
        ],
    ]),
    Case(name: "compute", source: """
        #include <metal_stdlib>
        using namespace metal;

        kernel void add_arrays(device const float* a [[buffer(0)]],
                               device const float* b [[buffer(1)]],
                               device float* result [[buffer(2)]],
                               uint index [[thread_position_in_grid]])
        {
            result[index] = a[index] + b[index];
        }

        kernel void scale(device float *data [[buffer(0)]],
                          constant float &factor [[buffer(1)]],
                          uint2 gid [[thread_position_in_grid]],
                          uint2 size [[threads_per_grid]])
        {
            data[gid.y * size.x + gid.x] *= factor;
        }
        """, expectations: [
        "scale": [
            "let size: vec2<u32> = _isomer_grid.xy;",
            "data[((gid.y * size.x) + gid.x)] *= factor;",
        ],
        "add_arrays": [
            "@group(0) @binding(0) var<storage, read> a: array<f32>;",
            "@group(0) @binding(2) var<storage, read_write> result: array<f32>;",
            "@group(1) @binding(0) var<uniform> _isomer_grid: vec3<u32>;",
            "@compute @workgroup_size(_isomer_wg_x, _isomer_wg_y, _isomer_wg_z)",
            "if (any(_isomer_global_invocation_id >= _isomer_grid)) { return; }",
            "result[index] = (a[index] + b[index]);",
        ],
    ], glslExpectations: [
        "scale": [
            "uvec2 size = _isomer_grid.xy;",
            "data.data[((gid.y * size.x) + gid.x)] *= factor.value;",
        ],
        "add_arrays": [
            "layout(local_size_x = ISOMER_WG_X, local_size_y = ISOMER_WG_Y, local_size_z = ISOMER_WG_Z) in;",
            "layout(std430, binding = ISOMER_BUFFER_K2) buffer _IsomerKBuffer2 { float data[]; } result;",
            "uniform highp uvec3 _isomer_grid;",
            "if (any(greaterThanEqual(gl_GlobalInvocationID, _isomer_grid))) { return; }",
            "result.data[index] = (a.data[index] + b.data[index]);",
        ],
    ]),
    Case(name: "language", source: """
        #include <metal_stdlib>
        using namespace metal;

        #define COUNT 4
        constant float weights[COUNT] = { 0.1, 0.2, 0.3, 0.4 };
        constant int kMode = 2;

        struct Particle {
            float3 position;
            float3 velocity;
            float life;
        };

        struct VertexIn {
            float2 position [[attribute(0)]];
            float4 color [[attribute(1)]];
            uint flags [[attribute(2)]];
        };

        struct VertexOut {
            float4 position [[position]];
            float4 color;
            uint flags;
        };

        void accumulate(thread float &total, float value) {
            total += value;
        }

        float weighted(float x) {
            float total = 0;
            for (int i = 0; i < COUNT; i++) {
                accumulate(total, weights[i] * x);
            }
            return total;
        }

        vertex VertexOut particle_vs(VertexIn in [[stage_in]],
                                     uint iid [[instance_id]],
                                     const device Particle *particles [[buffer(1)]]) {
            VertexOut out;
            Particle p = particles[iid];
            float2 pos = in.position + p.position.xy;
            pos.yx += float2(0.5, 0.25);
            out.position = float4(pos, 0, 1);
            out.color = in.color;
            out.color.rgb *= p.life > 0.5 ? 1.0 : 0.5;
            out.flags = in.flags;
            return out;
        }

        fragment float4 particle_fs(VertexOut in [[stage_in]]) {
            constexpr sampler linearSampler(filter::linear, address::repeat);
            float4 c = in.color;
            int mode = kMode;
            switch (mode) {
                case 0:
                    c = float4(1);
                    break;
                case 1:
                case 2:
                    c.a = weighted(c.a);
                    break;
                default:
                    break;
            }
            int n = 0;
            do {
                n++;
            } while (n < 3);
            if (in.flags & 1) {
                discard_fragment();
            }
            return c * (float)n;
        }

        kernel void update(device Particle *particles [[buffer(0)]],
                           constant float &dt [[buffer(1)]],
                           texture2d<float, access::write> output [[texture(0)]],
                           uint id [[thread_position_in_grid]]) {
            device Particle &p = particles[id];
            p.position += p.velocity * dt;
            p.life = max(p.life - dt, 0.0f);
            output.write(float4(p.life), uint2(id, 0));
        }
        """, expectations: [
        "particle_vs": [
            "@location(0) position: vec2<f32>,",
            "@location(2) flags: u32,",
            "@location(1) @interpolate(flat) flags: u32,",
            "@size(16) position: vec3<f32>,",
            "@builtin(instance_index) iid: u32",
            "var<storage, read> particles: array<Particle>;",
        ],
        "particle_fs": [
            "const kMode: i32 = 2;",
            "var<private> weights: array<f32, 4>",
            "fn accumulate(total: ptr<function, f32>, value: f32) {",
            "accumulate(&total, (weights[i] * x));",
            "loop {",
            "break if !((n < 3));",
            "discard;",
            "case 1, 2: {",
            "@group(1) @binding(96) var _isomer_sampler_linearSampler: sampler;",
        ],
        "update": [
            "var<storage, read_write> particles: array<Particle>;",
            "@group(0) @binding(32) var output: texture_storage_2d<rgba8unorm, write>;",
            "textureStore(output,",
        ],
    ], glslExpectations: [
        "particle_vs": [
            "layout(location = 2) in uint _isomer_a2;",
            "layout(location = 1) flat out uint _isomer_v1;",
            "vec3 position;\n    float _isomer_pad0;",
            "uint iid = uint(gl_InstanceID);",
            "m_out.color.rgb *= ((p.life > 0.5) ? 1.0 : 0.5);",
        ],
        "particle_fs": [
            "const int kMode = 2;",
            "const float[4] weights = float[4](0.1, 0.2, 0.3, 0.4);",
            "void accumulate(inout float total, float value) {",
            "accumulate(total, (weights[i] * x));",
            "} while ((n < 3));",
            "case 1: case 2:",
            "discard;",
            "if (((m_in.flags & 1u) != 0u)) {",
        ],
        "update": [
            "layout(std430, binding = ISOMER_BUFFER_K0) buffer _IsomerKBuffer0 { Particle data[]; } particles;",
            "layout(rgba8, binding = ISOMER_IMAGE_K0) writeonly uniform highp image2D m_output;",
            "particles.data[id].position += (particles.data[id].velocity * dt.value);",
            "imageStore(m_output, ivec2(uvec2(id, 0u)), vec4(particles.data[id].life));",
        ],
    ]),
]

let failures: [Failure] = [
    Failure(source: """
        vertex float4 v(device float *out [[buffer(0)]]) { out[0] = 1.0; return float4(0); }
        """, error: "cannot write a buffer"),
    Failure(source: """
        #if FOO
        #endif
        """, error: "#if"),
    Failure(source: """
        fragment float4 f(packed_float3 x [[stage_in]]) { return float4(0); }
        """, error: "packed"),
]

// Function constants (FunctionConstants.swift): sources specialized for
// values, then translated to both languages.
let functionConstantSource = """
    #include <metal_stdlib>
    using namespace metal;
    constant bool hasColor [[function_constant(0)]];
    constant int count [[function_constant(1)]];
    constant float scale [[function_constant(2)]];
    constant bool noColor = !hasColor;
    struct VIn {
        float2 p [[attribute(0)]];
        float4 c [[attribute(1), function_constant(hasColor)]];
    };
    struct VOut { float4 position [[position]]; float4 c; };
    vertex VOut fc_v(VIn in [[stage_in]]) {
        VOut o;
        o.position = float4(in.p * scale, 0, 1);
        if (hasColor) {
            o.c = in.c;
        } else {
            o.c = float4(float(count));
        }
        return o;
    }
    fragment float4 fc_f(VOut in [[stage_in]]) {
        if (is_function_constant_defined(count) && count > 2) { return in.c * float(count); }
        return noColor ? float4(0) : in.c;
    }
    """

// A condition `a && false` / `a || true` folds only where `a` does nothing:
// a call (a helper's, an atomic's) is kept, as it runs.
let sideEffectSource = """
    #include <metal_stdlib>
    using namespace metal;
    constant bool off [[function_constant(0)]];
    bool probe(float x) { return x > 0.25; }
    fragment float4 se_f(float4 p [[position]]) {
        float4 color = float4(0, 0, 0, 1);
        if (probe(p.x) && off) { color.r = 0.75; }
        if (p.y > 0.5 && off) { color.g = 0.625; }
        if (p.x > 2.0 || !off) { color.b = 0.875; }
        return color;
    }
    """

struct Specialization {
    var name: String
    var source: String = functionConstantSource
    var byName: [String: MSLConstantValue] = [:]
    var byIndex: [Int: MSLConstantValue] = [:]
    var entryPoint: String
    /// Substrings the WGSL and the GLSL must contain, and must not.
    var contains: [String] = []
    var glslContains: [String] = []
    var lacks: [String] = []
    var vertexInputs: Int?
    /// A substring of the error, where it must fail.
    var error: String?
    var missing: String?
}

let specializations: [Specialization] = [
    Specialization(
        name: "with color", byName: ["count": .int(3)], byIndex: [0: .bool(true), 2: .float(2)], entryPoint: "fc_v",
        contains: ["const scale: f32 = 2.0;", "in.c"], glslContains: ["const float scale = 2.0;"], lacks: ["count"],
        vertexInputs: 2),
    Specialization(
        name: "without color", byIndex: [0: .bool(false), 1: .int(-4), 2: .float(0.5)], entryPoint: "fc_v",
        contains: ["const count: i32 = -4;"], lacks: ["in.c"], vertexInputs: 1),
    Specialization(
        name: "count undefined, guarded", byIndex: [0: .bool(true)], entryPoint: "fc_f", lacks: ["count"]),
    Specialization(
        name: "count undefined, used", byIndex: [0: .bool(false), 2: .float(1)], entryPoint: "fc_v",
        error: "function constant 'count' has no value", missing: "count"),
    Specialization(
        name: "nothing given", entryPoint: "fc_v", error: "function constant 'hasColor' has no value", missing: "hasColor"),
    Specialization(
        name: "wrong type", byIndex: [0: .int(1)], entryPoint: "fc_v",
        error: "'hasColor' (index 0) is a bool but was given a int"),
    Specialization(
        name: "Int32.min", byIndex: [0: .bool(false), 1: .int(.min), 2: .float(1)], entryPoint: "fc_v",
        contains: ["2147483647"], glslContains: ["2147483647"], lacks: ["2147483648"]),
    Specialization(
        name: "NaN", byIndex: [0: .bool(true), 2: .float(.nan)], entryPoint: "fc_v",
        error: "'scale' (index 2) was given nan: a shader's float constant has to be finite"),
    Specialization(
        name: "infinity", byIndex: [0: .bool(true), 2: .float(-.infinity)], entryPoint: "fc_v",
        error: "'scale' (index 2) was given -inf"),
    // The call is kept with its branch's condition; the pure comparison's
    // branch folds away; `|| !off` folds to true.
    Specialization(
        name: "side effects", source: sideEffectSource, byIndex: [0: .bool(false)], entryPoint: "se_f",
        contains: ["probe(", "0.75", "0.875"], glslContains: ["probe(", "0.75"], lacks: ["0.625"]),
]

let functionConstantFailures: [Failure] = [
    Failure(source: "constant half h [[function_constant(0)]];", error: "only bool, int, uint and float"),
    Failure(source: "constant float2 h [[function_constant(0)]];", error: "only bool, int, uint and float"),
    Failure(source: "constant bool b [[function_constant(x)]];", error: "needs an index"),
    Failure(source: "constant bool a [[function_constant(0)]];\nconstant bool b [[function_constant(0)]];", error: "both have index 0"),
    Failure(source: "constant bool b [[function_constant(0)]] = true;", error: "can't have a value in the source"),
]

func checkFunctionConstants() -> Int {
    var failed = 0
    for test in specializations {
        do {
            let translator = try MSLTranslator(source: test.source)
            let specialized = test.byName.isEmpty && test.byIndex.isEmpty
                ? translator : try translator.specialized(byName: test.byName, byIndex: test.byIndex)
            let wgsl = try specialized.translate(entryPoint: test.entryPoint)
            let glsl = try specialized.translate(entryPoint: test.entryPoint, to: .glsl)
            if let error = test.error {
                print("FAIL function constants, \(test.name): translated, expected an error containing '\(error)'")
                failed += 1
                continue
            }
            for expected in test.contains where !wgsl.wgsl.contains(expected) {
                print("FAIL function constants, \(test.name): WGSL missing \(expected)\n\(wgsl.wgsl)")
                failed += 1
            }
            for expected in test.glslContains where !glsl.source.contains(expected) {
                print("FAIL function constants, \(test.name): GLSL missing \(expected)\n\(glsl.source)")
                failed += 1
            }
            for unwanted in test.lacks where wgsl.wgsl.contains(unwanted) || glsl.source.contains(unwanted) {
                print("FAIL function constants, \(test.name): has \(unwanted)\n\(wgsl.wgsl)")
                failed += 1
            }
            if let inputs = test.vertexInputs, wgsl.vertexInputs.count != inputs {
                print("FAIL function constants, \(test.name): \(wgsl.vertexInputs.count) vertex inputs, expected \(inputs)")
                failed += 1
            }
        } catch let error as MSLTranslationError {
            guard let expected = test.error, "\(error)".contains(expected) else {
                print("FAIL function constants, \(test.name): \(error)")
                failed += 1
                continue
            }
            if let missing = test.missing, error.missingFunctionConstant != missing {
                print("FAIL function constants, \(test.name): missingFunctionConstant \(error.missingFunctionConstant ?? "nil"), expected \(missing)")
                failed += 1
            }
        } catch {
            print("FAIL function constants, \(test.name): \(error)")
            failed += 1
        }
    }
    for failure in functionConstantFailures {
        do {
            _ = try MSLTranslator(source: failure.source).functionConstants()
            print("FAIL function constants: expected an error containing '\(failure.error)'")
            failed += 1
        } catch {
            if !"\(error)".contains(failure.error) {
                print("FAIL function constants: expected an error containing '\(failure.error)', got: \(error)")
                failed += 1
            }
        }
    }
    return failed
}

@main
enum TranslatorCheck {
    static func main() {
        let printWGSL = CommandLine.arguments.contains("--print")
        let printGLSL = CommandLine.arguments.contains("--print-glsl")
        var failed = 0

        for testCase in cases {
            do {
                let translator = try MSLTranslator(source: testCase.source)
                for (name, _) in translator.entryPoints {
                    let translated = try translator.translate(entryPoint: name)
                    if printWGSL {
                        print("// ===== \(testCase.name) / \(name)")
                        print(translated.wgsl)
                        print("// reflection: \(translated.reflectionJSON)")
                    }
                    for expected in testCase.expectations[name] ?? [] {
                        if !translated.wgsl.contains(expected) {
                            print("FAIL \(testCase.name)/\(name): missing \(expected)")
                            failed += 1
                        }
                    }
                    let glsl = try translator.translate(entryPoint: name, to: .glsl)
                    if printGLSL {
                        print("// ===== \(testCase.name) / \(name) (\(glsl.stage.rawValue))")
                        print(glsl.source)
                    }
                    for expected in testCase.glslExpectations[name] ?? [] {
                        if !glsl.source.contains(expected) {
                            print("FAIL \(testCase.name)/\(name) (GLSL): missing \(expected)")
                            failed += 1
                        }
                    }
                }
            } catch {
                print("FAIL \(testCase.name): \(error)")
                failed += 1
            }
        }

        for failure in failures {
            do {
                let translator = try MSLTranslator(source: failure.source)
                _ = try translator.translateAll()
                print("FAIL expected an error containing '\(failure.error)'")
                failed += 1
            } catch {
                if !"\(error)".contains(failure.error) {
                    print("FAIL expected an error containing '\(failure.error)', got: \(error)")
                    failed += 1
                }
            }
        }

        failed += checkFunctionConstants()

        if failed == 0 && !printWGSL && !printGLSL { print("ok") }
        if printWGSL && failed == 0 { print("// ok") }
    }
}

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

let swiftGPUShaders = metalDrawingShaders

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
        struct Packed { packed_float3 direction; float intensity; };
        fragment float4 packedLight(constant Packed &light [[buffer(0)]]) { return float4(light.direction, 1); }
        """, error: "packed"),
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

// A material's shaders as a big shader set writes them: many constants,
// vectors and halves among them, and constants nothing uses, of types the
// translator doesn't take (which must not fail).
let materialSource = """
    #include <metal_stdlib>
    using namespace metal;
    constant bool hasNormalMap [[function_constant(0)]];
    constant bool hasEmissive [[function_constant(1)]];
    constant bool hasFog [[function_constant(2)]];
    constant bool alphaTest [[function_constant(3)]];
    constant int lightCount [[function_constant(4)]];
    constant uint shadowCascades [[function_constant(5)]];
    constant float exposure [[function_constant(6)]];
    constant half gamma [[function_constant(7)]];
    constant float3 fogColor [[function_constant(8)]];
    constant float4 tint [[function_constant(9)]];
    constant half4 emissiveColor [[function_constant(10)]];
    constant half2 uvScale [[function_constant(11)]];
    constant int2 tileCount [[function_constant(12)]];
    constant uint3 groupSize [[function_constant(13)]];
    constant bool2 flipUV [[function_constant(14)]];
    constant bool4 channelMask [[function_constant(15)]];
    constant float2 uvOffset [[function_constant(16)]];
    constant int4 debugMode [[function_constant(17)]];
    constant half3 rimColor [[function_constant(18)]];
    constant uint4 unusedUint4 [[function_constant(19)]];
    // Unused, of types the translator doesn't take: declared, no error.
    constant short unusedShort [[function_constant(20)]];
    constant float4x4 unusedMatrix [[function_constant(21)]];
    constant ushort2 unusedUShort2 [[function_constant(22)]];
    constant char unusedChar [[function_constant(23)]];
    constant bool fogOrEmissive = hasFog || hasEmissive;
    struct VIn {
        float2 p [[attribute(0)]];
        float2 uv [[attribute(1)]];
        float3 n [[attribute(2), function_constant(hasNormalMap)]];
    };
    struct VOut { float4 position [[position]]; float2 uv; };
    vertex VOut mat_v(VIn in [[stage_in]]) {
        VOut o;
        float2 uv = in.uv * float2(uvScale) + uvOffset;
        if (flipUV.x) { uv.x = 1.0 - uv.x; }
        if (flipUV.y) { uv.y = 1.0 - uv.y; }
        o.uv = uv * float2(tileCount);
        o.position = float4(in.p, 0.0, 1.0);
        if (hasNormalMap) { o.position.z = in.n.z * 0.0; }
        return o;
    }
    fragment float4 mat_f(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]]) {
        float4 c = tex.sample(s, in.uv) * tint;
        float3 rgb = c.rgb;
        for (int i = 0; i < lightCount; i++) { rgb = rgb + float3(0.01); }
        if (hasEmissive) { rgb = rgb + float3(emissiveColor.rgb) * float(emissiveColor.a); }
        if (fogOrEmissive && hasFog) { rgb = mix(rgb, fogColor, 0.5); }
        rgb = pow(rgb * exposure, float3(1.0 / float(gamma))) + float3(rimColor) * 0.0;
        float a = c.a;
        if (is_function_constant_defined(shadowCascades) && shadowCascades > 2u) { a = a * 0.5; }
        if (alphaTest && a < 0.5) { discard_fragment(); }
        float4 result = float4(rgb, a) * float4(channelMask);
        if (debugMode.x != 0) { return float4(float(groupSize.x), float(debugMode.y), 0.0, 1.0); }
        return result;
    }
    """

/// Every material constant given (the bools by `bools`), by index and by
/// name as an app gives them.
func materialValues(_ bools: [Bool] = [true, true, true, false]) -> (byName: [String: MSLConstantValue], byIndex: [Int: MSLConstantValue]) {
    var byIndex: [Int: MSLConstantValue] = [:]
    for (index, value) in bools.enumerated() { byIndex[index] = .bool(value) }
    byIndex[4] = .int(2)
    byIndex[5] = .uint(3)
    byIndex[6] = .float(1.5)
    byIndex[7] = .half(2.25)
    let byName: [String: MSLConstantValue] = [
        "fogColor": .vector([.float(0.5), .float(0.25), .float(-1)]),
        "tint": .vector([.float(1), .float(0.75), .float(0.5), .float(1)]),
        "emissiveColor": .vector([.half(0.125), .half(0.5), .half(1), .half(0.25)]),
        "uvScale": .vector([.half(2), .half(-0.5)]),
        "tileCount": .vector([.int(4), .int(-3)]),
        "groupSize": .vector([.uint(8), .uint(4), .uint(1)]),
        "flipUV": .vector([.bool(false), .bool(true)]),
        "channelMask": .vector([.bool(true), .bool(true), .bool(false), .bool(true)]),
        "uvOffset": .vector([.float(0.0625), .float(0)]),
        "debugMode": .vector([.int(0), .int(7), .int(0), .int(0)]),
        "rimColor": .vector([.half(0.75), .half(0.5), .half(0.25)]),
    ]
    return (byName, byIndex)
}

// A constant of a type the translator doesn't take, used: an error naming it
// where it's used, none where its use is guarded and it has no value.
let unsupportedUseSource = """
    #include <metal_stdlib>
    using namespace metal;
    constant short steps [[function_constant(0)]];
    constant bool on [[function_constant(1)]];
    fragment float4 uu_f(float4 p [[position]]) {
        if (on) { return float4(float(steps)); }
        if (is_function_constant_defined(steps)) { return float4(float(steps) * 2.0); }
        return float4(1.0);
    }
    """

struct Specialization {
    var name: String
    var source: String = functionConstantSource
    var byName: [String: MSLConstantValue] = [:]
    var byIndex: [Int: MSLConstantValue] = [:]
    /// Constants given values of a type the translator doesn't take.
    var unrepresentable: Set<String> = []
    var entryPoint: String
    /// Substrings the WGSL and the GLSL must contain, and must not.
    var contains: [String] = []
    var glslContains: [String] = []
    var lacks: [String] = []
    var vertexInputs: Int?
    /// A substring of the error, where it must fail.
    var error: String?
    var missing: String?
    /// The constant of a type not taken the error names.
    var unsupported: String?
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

    // The material: vectors and halves written as constants of their types.
    Specialization(
        name: "material, fragment", source: materialSource, byName: materialValues().byName,
        byIndex: materialValues().byIndex, entryPoint: "mat_f",
        contains: [
            "const fogColor: vec3<f32> = vec3<f32>(0.5, 0.25, -1.0);",
            "const tint: vec4<f32> = vec4<f32>(1.0, 0.75, 0.5, 1.0);",
            "const emissiveColor: vec4<f32> = vec4<f32>(0.125, 0.5, 1.0, 0.25);",
            "const gamma: f32 = 2.25;",
            "const groupSize: vec3<u32> = vec3<u32>(8u, 4u, 1u);",
            "const channelMask: vec4<bool> = vec4<bool>(true, true, false, true);",
            "const debugMode: vec4<i32> = vec4<i32>(0, 7, 0, 0);",
            "const rimColor: vec3<f32> = vec3<f32>(0.75, 0.5, 0.25);",
            "const shadowCascades: u32 = 3u;",
        ],
        glslContains: [
            "const vec3 fogColor = vec3(0.5, 0.25, -1.0);",
            "const bvec4 channelMask = bvec4(true, true, false, true);",
            "const uvec3 groupSize = uvec3(8u, 4u, 1u);",
            "const ivec4 debugMode = ivec4(0, 7, 0, 0);",
        ],
        lacks: ["unused", "alphaTest", "discard"]),
    Specialization(
        name: "material, vertex", source: materialSource, byName: materialValues().byName,
        byIndex: materialValues().byIndex, entryPoint: "mat_v",
        contains: [
            "const uvScale: vec2<f32> = vec2<f32>(2.0, -0.5);",
            "const tileCount: vec2<i32> = vec2<i32>(4, -3);",
            "const uvOffset: vec2<f32> = vec2<f32>(0.0625, 0.0);",
        ],
        glslContains: ["const ivec2 tileCount = ivec2(4, -3);", "const vec2 uvScale = vec2(2.0, -0.5);"],
        lacks: ["unused", "fogColor"], vertexInputs: 3),
    // Without fog or emissive: their colors given, but not used, so not there.
    Specialization(
        name: "material, no fog or emissive", source: materialSource,
        byName: materialValues([false, false, false, true]).byName,
        byIndex: materialValues([false, false, false, true]).byIndex, entryPoint: "mat_f",
        contains: ["discard"], lacks: ["fogColor", "emissiveColor", "unused"]),
    // shadowCascades left out: its guarded use goes.
    Specialization(
        name: "material, a guarded constant undefined", source: materialSource,
        byName: materialValues().byName,
        byIndex: materialValues().byIndex.filter { $0.key != 5 }, entryPoint: "mat_f",
        lacks: ["shadowCascades"]),
    Specialization(
        name: "material, a half4 given a float4", source: materialSource,
        byName: materialValues().byName.merging(
            ["emissiveColor": .vector([.float(1), .float(1), .float(1), .float(1)])]) { $1 },
        byIndex: materialValues().byIndex, entryPoint: "mat_f",
        error: "'emissiveColor' (index 10) is a half4 but was given a float4"),
    Specialization(
        name: "material, a vector of two types", source: materialSource,
        byName: materialValues().byName.merging(["uvOffset": .vector([.float(1), .int(1)])]) { $1 },
        byIndex: materialValues().byIndex, entryPoint: "mat_v",
        error: "a vector has two to four components of one scalar type"),
    Specialization(
        name: "material, a NaN component", source: materialSource,
        byName: materialValues().byName.merging(["tint": .vector([.float(1), .float(.nan), .float(1), .float(1)])]) { $1 },
        byIndex: materialValues().byIndex, entryPoint: "mat_f",
        error: "'tint' (index 9) was given nan"),
    Specialization(
        name: "material, a half that isn't finite", source: materialSource,
        byName: materialValues().byName, byIndex: materialValues().byIndex.merging([7: .half(.infinity)]) { $1 },
        entryPoint: "mat_f", error: "'gamma' (index 7) was given inf"),

    // A constant of a type not taken: unused, nothing; used, an error naming it.
    Specialization(
        name: "unsupported, unused", source: unsupportedUseSource, byIndex: [1: .bool(false)], entryPoint: "uu_f",
        contains: ["1.0"], lacks: ["steps"]),
    Specialization(
        name: "unsupported, used", source: unsupportedUseSource, byIndex: [1: .bool(true)], entryPoint: "uu_f",
        error: "function constant 'steps' is a short, and this function uses it", unsupported: "steps"),
    Specialization(
        name: "unsupported, given a value and used where defined", source: unsupportedUseSource,
        byIndex: [1: .bool(false)], unrepresentable: ["steps"], entryPoint: "uu_f",
        error: "function constant 'steps' is a short", unsupported: "steps"),
    Specialization(
        name: "unsupported, unspecialized", source: unsupportedUseSource, entryPoint: "uu_f",
        error: "function constant 'on' has no value", missing: "on"),
]

let functionConstantFailures: [Failure] = [
    Failure(source: "constant bool b [[function_constant(x)]];", error: "needs an index"),
    Failure(source: "constant bool a [[function_constant(0)]];\nconstant bool b [[function_constant(0)]];", error: "both have index 0"),
    Failure(source: "constant bool b [[function_constant(0)]] = true;", error: "can't have a value in the source"),
]

func checkFunctionConstants() -> Int {
    var failed = 0
    for test in specializations {
        do {
            let translator = try MSLTranslator(source: test.source)
            let specialized = test.byName.isEmpty && test.byIndex.isEmpty && test.unrepresentable.isEmpty
                ? translator
                : try translator.specialized(byName: test.byName, byIndex: test.byIndex, unrepresentable: test.unrepresentable)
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
            if let unsupported = test.unsupported, error.unsupportedFunctionConstant != unsupported {
                print("FAIL function constants, \(test.name): unsupportedFunctionConstant \(error.unsupportedFunctionConstant ?? "nil"), expected \(unsupported)")
                failed += 1
            }
        } catch {
            print("FAIL function constants, \(test.name): \(error)")
            failed += 1
        }
    }
    failed += checkMaterialVariants()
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

/// The material's declarations (none fails, those of types not taken marked
/// so), then every variant of its four bools, both entry points in both
/// languages, as a shader set's pipelines specialize it.
func checkMaterialVariants() -> Int {
    var failed = 0
    do {
        let translator = try MSLTranslator(source: materialSource)
        let constants = try translator.functionConstants()
        let unsupported = constants.filter { !$0.isSupported }.map(\.name)
        if constants.count != 24 || unsupported != ["unusedShort", "unusedMatrix", "unusedUShort2", "unusedChar"] {
            print("FAIL function constants, material: \(constants.count) constants, not taken: \(unsupported)")
            failed += 1
        }
        if let gamma = constants.first(where: { $0.name == "gamma" }), gamma.typeName != "half" || !gamma.isSupported {
            print("FAIL function constants, material: gamma is \(gamma)")
            failed += 1
        }
        var outputs: Set<String> = []
        for variant in 0..<16 {
            let bools = (0..<4).map { variant & (1 << $0) != 0 }
            let values = materialValues(bools)
            let specialized = try translator.specialized(byName: values.byName, byIndex: values.byIndex)
            for entryPoint in ["mat_v", "mat_f"] {
                let wgsl = try specialized.translate(entryPoint: entryPoint)
                let glsl = try specialized.translate(entryPoint: entryPoint, to: .glsl)
                outputs.insert(wgsl.wgsl)
                outputs.insert(glsl.source)
            }
        }
        // The vertex function changes with hasNormalMap alone, the fragment
        // function with the other three: 2 + 8 shaders a language.
        if outputs.count != 20 {
            print("FAIL function constants, material variants: \(outputs.count) distinct shaders, expected 20")
            failed += 1
        }
    } catch {
        print("FAIL function constants, material variants: \(error)")
        failed += 1
    }
    return failed
}

// A uniform-compatible layout is an option for the WebGPU executor. The
// original WGSL and its reflection must still describe a storage binding.
private func checkUniformSizes() -> Int {
    var failures = 0
    func check(_ shader: TranslatedEntryPoint, _ index: Int, _ name: String, _ type: String,
               _ size: Int?, writable: Bool = false) {
        let group = shader.stage == .fragment ? 1 : 0
        let access = writable ? "read_write" : "read"
        let kind = writable ? "storage" : "read-only-storage"
        let line = "@group(\(group)) @binding(\(index)) var<storage, \(access)> \(name): \(type);"
        let extra = size.map { ",\"uniformSize\":\($0)" } ?? ""
        let record = "{\"group\":\(group),\"binding\":\(index),\"index\":\(index),"
            + "\"name\":\"\(name)\",\"kind\":\"\(kind)\"\(extra)}"
        guard let binding = shader.bindings.first(where: { $0.metalIndex == index }),
              binding.group == group, binding.binding == index, binding.name == name,
              binding.kind == (writable ? .storageReadWrite : .storageRead), binding.uniformSize == size,
              shader.wgsl.contains(line), shader.reflectionJSON.contains(record) else {
            print("FAIL \(shader.name) expected \(line) and \(record)\n\(shader.reflectionJSON)\n\(shader.wgsl)")
            failures += 1
            return
        }
    }

    do {
        // The Tokyo scene's Draw layout has two matrices and fifteen float4s.
        // The second slot is a pointer in one stage and a fixed value in the other.
        let mesh = try MSLTranslator(source: """
            struct Draw {
                float4x4 clip;
                float4 tint, options, inverseX, inverseY, inverseZ, ambient;
                float4 lightDirection, lightColor, direction2, color2, direction3, color3;
                float4x4 model;
                float4 eye, properties, emission;
            };
            struct Palette { float4 colors[4]; };
            vertex float4 meshVertex(uint vid [[vertex_id]], constant float4 *records [[buffer(2)]],
                                     constant Draw &draw [[buffer(1)]]) {
                return draw.clip * records[vid];
            }
            fragment float4 meshFragment(constant Draw &draw [[buffer(1)]],
                                         constant Palette &records [[buffer(2)]]) {
                return draw.emission + records.colors[2];
            }
            """)
        let vertex = try mesh.translate(entryPoint: "meshVertex")
        let fragment = try mesh.translate(entryPoint: "meshFragment")
        check(vertex, 1, "draw", "Draw", 368)
        check(vertex, 2, "records", "array<vec4<f32>>", nil)
        check(fragment, 1, "draw", "Draw", 368)
        check(fragment, 2, "records", "Palette", 64)
        if !vertex.wgsl.contains("draw.clip") || !vertex.wgsl.contains("records[vid]")
            || !fragment.wgsl.contains("draw.emission") || !fragment.wgsl.contains("records.colors[2]") {
            print("FAIL direct WGSL buffer access\n\(vertex.wgsl)\n\(fragment.wgsl)")
            failures += 1
        }

        // A dynamic subscript does not change a known array stride.
        // Only the member with a 16-byte stride can use a uniform.
        let indexed = try MSLTranslator(source: """
            struct Colors { float4 members[4]; };
            struct Weights { float members[4]; };
            vertex float4 indexed(uint i [[vertex_id]], constant Colors &colors [[buffer(0)]],
                                  constant Weights &weights [[buffer(1)]],
                                  constant array<float4, 4> &extra [[buffer(2)]]) {
                return colors.members[i] * weights.members[i] + extra[i];
            }
            """).translate(entryPoint: "indexed")
        check(indexed, 0, "colors", "Colors", 64)
        check(indexed, 1, "weights", "Weights", nil)
        check(indexed, 2, "extra", "array<vec4<f32>, 4>", nil)

        let buffers = try MSLTranslator(source: """
            kernel void copyValue(constant float4 *first [[buffer(0)]],
                                  device const float4 &inputValue [[buffer(1)]],
                                  device float4 &outputValue [[buffer(2)]]) {
                outputValue = *first + inputValue;
            }
            """).translate(entryPoint: "copyValue")
        check(buffers, 0, "first", "array<vec4<f32>>", nil)
        check(buffers, 1, "inputValue", "vec4<f32>", nil)
        check(buffers, 2, "outputValue", "vec4<f32>", nil, writable: true)

        let renderer = try MSLTranslator(source: swiftGPUShaders)
        check(try renderer.translate(entryPoint: "tex_vs"), 1, "transform", "mat4x4<f32>", 64)
        for language in [ShaderLanguage.glsl, .hlsl] {
            let shader = try renderer.translate(entryPoint: "tex_vs", to: language)
            if shader.bindings.contains(where: { $0.uniformSize != nil }) || shader.reflectionJSON.contains("uniformSize") {
                print("FAIL \(language) reported WGSL uniform sizes")
                failures += 1
            }
        }
    } catch {
        print("FAIL uniform buffer reflection \(error)")
        failures += 1
    }

    // The first three arrays are all 32 bytes. Only the float4 array
    // has the stride required for an unmodified WGSL uniform.
    let layouts: [(String, Int?)] = [
        ("float4 values[2];", 32),
        ("float2 values[4];", nil),
        ("float values[8];", nil),
        ("array<float4, 2> values;", 32),
        ("array<half4, 2> values;", nil),
        ("float3 direction; float gain;", 32),
        ("float3x3 basis;", 48),
        ("float3x2 basis;", 24),
        ("bool enabled;", nil),
        ("half4 color;", nil),
        ("ushort count;", nil),
        ("float4 tint; Pair child; float4 tail;", 48),
        ("float2 offset; Pair child;", nil),  // child starts at byte 8
        ("Pair child; float gain;", nil),     // gain follows after only 8 bytes
        ("BadStride child;", nil),
    ]
    for (fields, size) in layouts {
        do {
            let shader = try MSLTranslator(source: """
                struct Pair { float2 xy; };
                struct BadStride { float2 values[2]; };
                struct Params { \(fields) };
                fragment float4 probe(constant Params &params [[buffer(3)]]) { return float4(1); }
                """).translate(entryPoint: "probe")
            check(shader, 3, "params", "Params", size)
            if fields.hasPrefix("float3 direction") && !shader.wgsl.contains("@size(16) direction: vec3<f32>,") {
                print("FAIL float3 lost its Metal padding\n\(shader.wgsl)")
                failures += 1
            }
        } catch {
            print("FAIL uniform layout \(fields) \(error)")
            failures += 1
        }
    }
    return failures
}

// Run the renderer's six entry points through the Direct3D source path.
// The native compiler and actual device binding are separate backend checks.
private func checkHLSL() -> Int {
    var failures = 0
    do {
        let translator = try MSLTranslator(source: swiftGPUShaders)
        let programs = try translator.translateAll(to: .hlsl)
        for name in rendererHLSLGolden.keys.sorted() {
            guard let shader = programs.first(where: { $0.name == name }),
                  shader.language == .hlsl, shader.entryName == "main" else {
                print("FAIL HLSL missing \(name)")
                failures += 1
                continue
            }
            if CommandLine.arguments.contains("--print-hlsl") {
                print("// ===== \(name) (\(shader.stage.rawValue))")
                print(shader.source)
            }
            if shader.source != rendererHLSLGolden[name] {
                print("FAIL HLSL \(name) differs from RendererHLSLGolden.swift")
                print(shader.source)
                failures += 1
            }
            if name == "tex_fs" && (shader.bindings.map(\.metalIndex) != [0, 0]
                || shader.bindings.map(\.binding) != [32, 0]) {
                print("FAIL HLSL texture/sampler reflection")
                failures += 1
            }
        }
        let varyingSource = """
        struct V { float4 p [[position]]; uint id; float2 uv; };
        vertex V vert(uint i [[vertex_id]]) {
            V v; v.p = float4(1.0); v.id = i; v.uv = float2(0.0); return v;
        }
        """
        let matched = varyingSource + "\nfragment float4 frag(V f [[stage_in]]) { return float4(f.uv, 0.0, 1.0); }"
        let fields = try MSLTranslator(source: matched).translateAll(to: .hlsl)
        if fields.count != 2 || !fields.allSatisfy({ $0.source.contains("nointerpolation uint msl_id : TEXCOORD0;\n    float2 msl_uv : TEXCOORD1;") }) {
            print("FAIL HLSL varying linkage")
            failures += 1
        }
        let reordered = varyingSource + "\nstruct F { float2 uv; uint id; };\nfragment float4 frag(F f [[stage_in]]) { return float4(f.uv, 0.0, 1.0); }"
        do {
            _ = try MSLTranslator(source: reordered).translateAll(to: .hlsl)
            print("FAIL HLSL accepted a reordered fragment signature")
            failures += 1
        } catch let error as MSLTranslationError {
            if error.location == nil || !error.description.contains("stage_in") {
                print("FAIL unexpected linkage diagnostic: \(error)")
                failures += 1
            }
        }
        for expr in ["m[3]", "float4(1.0) * m", "float4(0.5h)"] {
            let source = "vertex float4 v(constant float4x4 &m [[buffer(0)]]) {\nreturn \(expr); }"
            do {
                _ = try MSLTranslator(source: source).translateAll(to: .hlsl)
                print("FAIL HLSL accepted \(expr)")
                failures += 1
            } catch let error as MSLTranslationError {
                if error.location?.line != 2 {
                    print("FAIL wrong location for \(expr): \(error)")
                    failures += 1
                }
            }
        }
        let unsupported = try MSLTranslator(source: "kernel void k(uint i [[thread_position_in_grid]]) {}")
        do {
            _ = try unsupported.translateAll(to: .hlsl)
            print("FAIL HLSL accepted a kernel")
            failures += 1
        } catch let error as MSLTranslationError {
            if error.location == nil { failures += 1 }
        }
    } catch {
        print("FAIL HLSL \(error)")
        failures += 1
    }
    return failures
}

@main
enum TranslatorCheck {
    static func main() {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--emit-hlsl" {
            do {
                let shaders = try MSLTranslator(source: swiftGPUShaders).translateAll(to: .hlsl)
                guard let shader = shaders.first(where: { $0.name == CommandLine.arguments[2] }) else {
                    fatalError("Unknown renderer shader")
                }
                print(shader.source)
                return
            } catch { fatalError("Renderer translation failed: \(error)") }
        }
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
        failed += checkUniformSizes()
        failed += checkHLSL()

        if failed == 0 && !printWGSL && !printGLSL { print("ok") }
        if printWGSL && failed == 0 { print("// ok") }
    }
}

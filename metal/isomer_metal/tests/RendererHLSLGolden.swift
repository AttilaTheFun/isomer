// Exact renderer programs, factored only where the compiler repeats the
// same block. Review changes against translator_check --print-hlsl.
private let varyingDeclarations = """
struct msl_TexVSOut {
    float4 msl_position : SV_Position;
    float2 msl_uv : TEXCOORD0;
};
struct msl_ColorVSOut {
    float4 msl_position : SV_Position;
    float4 msl_color : TEXCOORD1;
};
struct msl_RectVSOut {
    float4 msl_position : SV_Position;
    float2 msl_local : TEXCOORD2;
    float2 msl_halfSize : TEXCOORD3;
    float msl_radius : TEXCOORD4;
    float msl_border : TEXCOORD5;
    float4 msl_color : TEXCOORD1;
};
"""

private let vertexBindings = """
StructuredBuffer<float> msl_verts : register(t0);
cbuffer transform1 : register(b1) { column_major float4x4 msl_transform; };
"""

private let textureBindings = """
Texture2D<float4> msl_tex : register(t32);
SamplerState msl_s : register(s0);
"""

private let roundBoxFunction = """
float msl_sdRoundBox(float2 msl_p, float2 msl_b, float msl_r) {
float2 msl_q = ((abs(msl_p) - msl_b) + ((float2)(msl_r)));
return ((length(max(msl_q, ((float2)(0.0)))) + min(max(msl_q.x, msl_q.y), 0.0)) - msl_r);
}
"""

private let vertexPrefix = [varyingDeclarations, vertexBindings, roundBoxFunction].joined(separator: "\n") + "\n"
private let fragmentPrefix = [varyingDeclarations, roundBoxFunction].joined(separator: "\n") + "\n"

let rendererHLSLGolden: [String: String] = [
    "tex_vs": vertexPrefix + """
msl_TexVSOut main(uint msl_vid : SV_VertexID) {
uint msl_base = (msl_vid * 4);
msl_TexVSOut msl_out;
msl_out.msl_position = mul(msl_transform, float4(msl_verts[msl_base], msl_verts[(msl_base + 1)], 0.0, 1.0));
msl_out.msl_uv = float2(msl_verts[(msl_base + 2)], msl_verts[(msl_base + 3)]);
return msl_out;
}
""",
    "tex_fs": [varyingDeclarations, textureBindings, roundBoxFunction, """
float4 main(msl_TexVSOut msl_in) : SV_Target0 {
return msl_tex.Sample(msl_s, msl_in.msl_uv);
}
"""].joined(separator: "\n"),
    "color_vs": vertexPrefix + """
msl_ColorVSOut main(uint msl_vid : SV_VertexID) {
uint msl_base = (msl_vid * 6);
msl_ColorVSOut msl_out;
msl_out.msl_position = mul(msl_transform, float4(msl_verts[msl_base], msl_verts[(msl_base + 1)], 0.0, 1.0));
msl_out.msl_color = float4(msl_verts[(msl_base + 2)], msl_verts[(msl_base + 3)], msl_verts[(msl_base + 4)], msl_verts[(msl_base + 5)]);
return msl_out;
}
""",
    "color_fs": fragmentPrefix + """
float4 main(msl_ColorVSOut msl_in) : SV_Target0 {
return msl_in.msl_color;
}
""",
    "rect_vs": vertexPrefix + """
msl_RectVSOut main(uint msl_vid : SV_VertexID) {
uint msl_base = (msl_vid * 12);
msl_RectVSOut msl_out;
msl_out.msl_position = mul(msl_transform, float4(msl_verts[msl_base], msl_verts[(msl_base + 1)], 0.0, 1.0));
msl_out.msl_local = float2(msl_verts[(msl_base + 2)], msl_verts[(msl_base + 3)]);
msl_out.msl_halfSize = float2(msl_verts[(msl_base + 4)], msl_verts[(msl_base + 5)]);
msl_out.msl_radius = msl_verts[(msl_base + 6)];
msl_out.msl_border = msl_verts[(msl_base + 7)];
msl_out.msl_color = float4(msl_verts[(msl_base + 8)], msl_verts[(msl_base + 9)], msl_verts[(msl_base + 10)], msl_verts[(msl_base + 11)]);
return msl_out;
}
""",
    "rect_fs": fragmentPrefix + """
float4 main(msl_RectVSOut msl_in) : SV_Target0 {
float msl_r = min(msl_in.msl_radius, min(msl_in.msl_halfSize.x, msl_in.msl_halfSize.y));
float msl_d = msl_sdRoundBox(msl_in.msl_local, msl_in.msl_halfSize, msl_r);
float msl_alpha;
if ((msl_in.msl_border > 0.0)) {
{
msl_alpha = (1.0 - smoothstep((-0.75), 0.75, (abs(msl_d) - (msl_in.msl_border * 0.5))));
}
} else {
{
msl_alpha = (1.0 - smoothstep((-0.75), 0.75, msl_d));
}
}
return float4(msl_in.msl_color.rgb, (msl_in.msl_color.a * msl_alpha));
}
""",
]

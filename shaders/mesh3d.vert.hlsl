cbuffer FrameUBO : register(b0, space1) {
    float4x4 u_view_proj;
    float4   u_light_dir;   // xyz = normalized direction toward light, w = ambient
};

cbuffer DrawUBO : register(b1, space1) {
    float4x4 u_model;
    float4   u_tint;        // rgb = multiplier/tint, a = emissive boost (0..1)
};

struct VSIn {
    float3 pos    : TEXCOORD0;
    float3 normal : TEXCOORD1;
    float4 color  : TEXCOORD2;
};

struct VSOut {
    float4 clip_pos : SV_Position;
    float3 normal_w : TEXCOORD0;
    float4 color    : TEXCOORD1;
    float  emissive : TEXCOORD2;
    float3 light_d  : TEXCOORD3;
    float  ambient  : TEXCOORD4;
};

VSOut main(VSIn v) {
    VSOut o;
    float4 world_pos = mul(u_model, float4(v.pos, 1.0));
    o.clip_pos = mul(u_view_proj, world_pos);
    o.normal_w = normalize(mul((float3x3)u_model, v.normal));
    o.color = float4(v.color.rgb * u_tint.rgb, v.color.a);
    o.emissive = u_tint.a;
    o.light_d = u_light_dir.xyz;
    o.ambient = u_light_dir.w;
    return o;
}

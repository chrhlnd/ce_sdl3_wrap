struct PSIn {
    float4 clip_pos : SV_Position;
    float3 normal_w : TEXCOORD0;
    float4 color    : TEXCOORD1;
    float  emissive : TEXCOORD2;
    float3 light_d  : TEXCOORD3;
    float  ambient  : TEXCOORD4;
};

float4 main(PSIn p) : SV_Target0 {
    float3 n = normalize(p.normal_w);
    float3 l = normalize(p.light_d);
    float ndl = max(dot(n, l), 0.0);
    // Subtle rim/fill from opposite side so dark facets remain readable
    float fill = max(dot(n, float3(-l.x, 0.3, -l.z)), 0.0) * 0.18;
    float lit = saturate(p.ambient + ndl * (1.0 - p.ambient) + fill);
    float3 rgb = lerp(p.color.rgb * lit, p.color.rgb, saturate(p.emissive));
    return float4(rgb, p.color.a);
}

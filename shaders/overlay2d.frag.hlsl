struct PSIn {
    float4 clip_pos : SV_Position;
    float4 color    : TEXCOORD0;
};

float4 main(PSIn p) : SV_Target0 {
    return p.color;
}

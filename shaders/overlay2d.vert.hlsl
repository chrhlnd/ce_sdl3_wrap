cbuffer OverlayUBO : register(b0, space1) {
    float4 u_screen_size; // xy = width, height
};

struct VSIn {
    float2 pos   : TEXCOORD0;
    float4 color : TEXCOORD1;
};

struct VSOut {
    float4 clip_pos : SV_Position;
    float4 color    : TEXCOORD0;
};

VSOut main(VSIn v) {
    VSOut o;
    float ndc_x = (v.pos.x / u_screen_size.x) * 2.0 - 1.0;
    float ndc_y = 1.0 - (v.pos.y / u_screen_size.y) * 2.0;
    o.clip_pos = float4(ndc_x, ndc_y, 0.0, 1.0);
    o.color = v.color;
    return o;
}

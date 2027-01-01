#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float craftHash(float2 p) { p = fract(p * float2(123.34,456.21)); p += dot(p,p + 45.32); return fract(p.x * p.y); }
static float craftNoise(float2 p) {
    float2 i = floor(p), f = fract(p); f = f * f * (3 - 2 * f);
    return mix(mix(craftHash(i),craftHash(i + float2(1,0)),f.x),mix(craftHash(i + float2(0,1)),craftHash(i + 1),f.x),f.y);
}
static float craftCloud(float2 p) { float v = 0, a = 0.5; for (int i = 0; i < 4; i++) { v += a * craftNoise(p); p = p * 2.03 + 17.1; a *= 0.5; } return v; }

/// Planed maple. Long, fine fibres with little contrast, a slow change of tone, and now and then a small knot the fibres bend around.
/// The grain runs along y, or along x where `lying` is set. `low` and `high` are the tones of the wood.
[[ stitchable ]] half4 shelfWood(float2 at,half4 color,float lying,float seed,half4 low,half4 high) {
    float2 p = lying > 0.5 ? at.yx : at; p += float2(seed * 37.3,seed * 71.9);
    float2 cell = float2(118,176), home = floor(p / cell); float knot = 0;
    for (int i = -1; i <= 1; i++) for (int j = -1; j <= 1; j++) {
        float2 c = home + float2(i,j); float luck = craftHash(c + 3.1);
        if (luck < 0.88) continue;
        float2 d = p - (c + 0.2 + 0.6 * float2(craftHash(c + 7.7),craftHash(c + 11.3))) * cell; d.y *= 0.42;
        float k = exp(-dot(d,d) / 11.0); knot = max(knot,k * (luck - 0.5)); p.x -= d.x * exp(-dot(d,d) / 210.0) * 0.55;
    }
    p.x += (craftNoise(float2(p.x * 0.012,p.y * 0.0045)) - 0.5) * 16;
    float tone = craftCloud(float2(p.x * 0.026,p.y * 0.0016));
    float fibre = craftNoise(float2(p.x * 0.55,p.y * 0.006)) * 0.5 + craftNoise(float2(p.x * 1.7,p.y * 0.012)) * 0.32 + craftNoise(float2(p.x * 3.6,p.y * 0.05)) * 0.18;
    float streak = smoothstep(0.70,0.92,craftNoise(float2(p.x * 0.34 + 90,p.y * 0.0032)));
    float3 wood = mix(float3(low.rgb),float3(high.rgb),clamp(tone * 0.75 + fibre * 0.42 - 0.08,0.0,1.0));
    // Darker wood is redder, not greyer.
    wood *= 1 - (streak * 0.045 + knot * 0.55) * float3(0.70,1.0,1.25);
    return half4(half3(wood) * color.a,color.a);
}

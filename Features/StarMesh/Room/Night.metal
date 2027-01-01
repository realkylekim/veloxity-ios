#include <metal_stdlib>
using namespace metal;

static float metalHash(float2 p) { p = fract(p * float2(234.34, 435.345)); p += dot(p, p + 34.23); return fract(p.x * p.y); }
static float metalCloud(float2 p) {
    float2 c = floor(p), f = fract(p); f = f * f * f * (f * (f * 6 - 15) + 10);
    return mix(mix(metalHash(c), metalHash(c + float2(1, 0)), f.x), mix(metalHash(c + float2(0, 1)), metalHash(c + 1), f.x), f.y);
}
/// Blasted titanium. `pools` holds one patch of colour after the other: where, how wide, and which colour. They lie in the
/// metal like breath on glass and run into each other. `tilt` is how the card is held.
[[ stitchable ]] half4 cardMetal(float2 at, half4 color, float2 size, float2 tilt, device const float *pools, int count) {
    float2 p = at / size.x, w = p + 0.10 * (float2(metalCloud(p * 2.6 + 3.1), metalCloud(p * 2.6 + 17.7)) - 0.5);
    float3 metal = float3(0.905, 0.902, 0.895) - 0.035 * p.y;
    for (int i = 0; i + 5 < count; i += 6) {
        float2 d = w - float2(pools[i], pools[i + 1]) - tilt * 0.05; float wide = pools[i + 2];
        metal = mix(metal, float3(pools[i + 3], pools[i + 4], pools[i + 5]), 0.86 * exp(-dot(d, d) / (wide * wide)));
    }
    // One broad window of light that wanders as the card is turned, and the grain of the blasting.
    float band = dot(p, float2(0.80, 0.60)) - 0.46 - tilt.x * 1.5 - tilt.y * 1.1;
    metal += 0.085 * exp(-band * band * 11) - 0.05 * exp(-(band + 0.55) * (band + 0.55) * 7);
    metal += (metalHash(floor(at * 3)) - 0.5) * 0.030 + (metalCloud(at * 1.3) - 0.5) * 0.014;
    return half4(half3(saturate(metal)) * color.a, color.a);
}

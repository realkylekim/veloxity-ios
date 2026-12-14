#include <metal_stdlib>
using namespace metal;

struct TMVertexOut {
    float4 position [[position]];
    float2 uv;
};

struct TMChamberUniforms {
    float2 resolution;
    float progress;
    float velocity;
    float2 vanishingPoint;
    float2 parallax;
    float4 accentColor;
    float isDark;
    float motionAllowed;
    float2 _pad;
};

struct TMBokehUniforms {
    float2 texelSize;
    float blurRadiusPx;
    float highlightBoost;
};

vertex TMVertexOut tmFullScreenVertex(uint vertexID [[vertex_id]]) {
    float2 pos = float2(
        (vertexID == 1) ? 3.0f : -1.0f,
        (vertexID == 2) ? 3.0f : -1.0f
    );
    TMVertexOut out;
    out.position = float4(pos, 0.0f, 1.0f);
    out.uv = float2((pos.x + 1.0f) * 0.5f, 1.0f - (pos.y + 1.0f) * 0.5f);
    return out;
}

static inline float tmHash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031f);
    p3 += dot(p3, p3.yzx + 33.33f);
    return fract((p3.x + p3.y) * p3.z);
}

/// Restrained monochrome architectural optical chamber designed to illuminate Apple Liquid Glass
/// without blue/purple tint pollution. Subtle tonal ribs shift smoothly with camera progress.
fragment float4 tmChamberFragment(
    TMVertexOut in [[stage_in]],
    constant TMChamberUniforms& u [[buffer(0)]]
) {
    float aspect = max(u.resolution.x, 1.0f) / max(u.resolution.y, 1.0f);
    float2 vp = clamp(u.vanishingPoint + u.parallax * 0.035f, float2(0.24f, 0.08f), float2(0.76f, 0.42f));

    float2 delta = in.uv - vp;
    float2 metric = float2(delta.x * aspect, delta.y);
    float radial = length(metric);

    // Pure neutral obsidian studio (dark) or architectural mist pearl (light). Zero teal/purple wash.
    float3 outerTone = (u.isDark > 0.5f)
        ? float3(0.028f, 0.030f, 0.034f)
        : float3(0.922f, 0.928f, 0.938f);
    float3 horizonTone = (u.isDark > 0.5f)
        ? float3(0.118f, 0.124f, 0.136f)
        : float3(0.975f, 0.978f, 0.985f);
    float3 ribTone = (u.isDark > 0.5f)
        ? float3(0.165f, 0.172f, 0.186f)
        : float3(0.835f, 0.845f, 0.862f);

    // Architectural vanishing-point horizon beam + soft planar depth sweeps (zero concentric rings).
    float beamWidth = exp(-pow(delta.x * aspect * 1.95f, 2.0f));
    float corridorGlow = exp(-radial * 1.80f) * 0.65f + beamWidth * smoothstep(0.02f, 0.36f, radial) * exp(-radial * 1.05f) * 0.35f;

    float horizonY = max(abs(in.uv.y - vp.y), 0.025f);
    float planeCoord = log2(horizonY);
    float phase = (u.motionAllowed > 0.5f) ? (u.progress * 0.44f) : 0.0f;
    float depthPlane = 0.5f + 0.5f * cos((planeCoord * 3.2f + phase) * 6.2831853f);
    float planeMask = smoothstep(0.04f, 0.20f, abs(in.uv.y - vp.y)) * exp(-abs(in.uv.y - vp.y) * 1.65f) * beamWidth;
    float ribGain = depthPlane * planeMask * (u.isDark > 0.5f ? 0.16f : 0.12f);

    float3 color = mix(outerTone, horizonTone, clamp(corridorGlow, 0.0f, 1.0f));
    color = mix(color, ribTone, clamp(ribGain, 0.0f, 0.35f));

    // Gentle vignette at extreme screen corners keeps foreground chrome grounded.
    float vignette = smoothstep(0.35f, 1.15f, length((in.uv - 0.5f) * float2(aspect, 1.0f)));
    if (u.isDark > 0.5f) {
        color *= mix(1.0f, 0.78f, vignette * 0.55f);
    } else {
        color = mix(color, float3(0.885f, 0.892f, 0.906f), vignette * 0.38f);
    }

    float dither = (tmHash12(in.uv * u.resolution) - 0.5f) / 255.0f;
    return float4(clamp(color + dither, 0.0f, 1.0f), 1.0f);
}

/// 42-tap stratified Golden-Angle circular optical aperture kernel running at full Retina resolution
/// with smooth radial disc feathering to prevent crisp typography ghosting or pixelated bokeh.
fragment float4 tmOpticalBokehFragment(
    TMVertexOut in [[stage_in]],
    texture2d<float, access::sample> sourceTexture [[texture(0)]],
    constant TMBokehUniforms& u [[buffer(0)]]
) {
    constexpr sampler texSampler(coord::normalized, address::clamp_to_edge, filter::linear);

    const int kSampleCount = 42;
    const float kGoldenAngle = 2.39996323f;

    float radius = max(u.blurRadiusPx, 0.0f);
    if (radius < 0.3f) {
        return sourceTexture.sample(texSampler, in.uv);
    }

    float4 accum = float4(0.0f);
    float totalWeight = 0.0f;

    // Include slight central aperture bias for tight near-focal planes so text stays cohesive without double-vision.
    float nearBias = 1.0f - smoothstep(2.0f, 10.0f, radius);

    for (int i = 0; i < kSampleCount; ++i) {
        float t = (float(i) + 0.5f) / float(kSampleCount);
        float radialNorm = pow(t, mix(0.50f, 0.68f, nearBias));
        float r = radialNorm * radius;
        float theta = float(i) * kGoldenAngle;
        float2 offset = float2(cos(theta), sin(theta)) * r * u.texelSize;

        float4 s = sourceTexture.sample(texSampler, clamp(in.uv + offset, float2(0.0f), float2(1.0f)));
        float apertureFeather = 1.0f - smoothstep(0.72f, 1.0f, radialNorm) * 0.45f;
        float lum = dot(s.rgb, float3(0.2126f, 0.7152f, 0.0722f));
        float specularWeight = 1.0f + u.highlightBoost * smoothstep(0.68f, 1.0f, lum) * 0.50f;
        float w = apertureFeather * specularWeight;
        accum += s * w;
        totalWeight += w;
    }

    return accum / max(totalWeight, 0.0001f);
}

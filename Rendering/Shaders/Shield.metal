#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The room in which words are covered and brought back. Only what lies behind the words is drawn here, so the glass
// can bend it and the words stay sharp.

struct ShieldRoom {
    float2 size;
    float4 paper, tint;
    float sweep, sweeping;     // where the light is, in points, and how strong
    float link, flow;          // how far the way outside is drawn, and what moves along it
    float2 way;                // where the way begins at the glass, and where it ends below the message
    float3 glass; float open;
};

static float shieldForm(float2 q) {
    // It ends in a point. Below that only the distance to the point counts.
    if (q.y > 0.96) return length(q - float2(0.0, 0.96));
    // Half as wide as high; flat shoulders that dip to the middle, sides that run together below.
    float side = 0.92 * (1.0 - pow(saturate((q.y + 0.05) / 1.01), 2.35));
    float a = abs(q.x) - side, b = -q.y - 0.90 + 0.13 * smoothstep(0.0, 0.95, abs(q.x)) , k = 0.16;
    float h = saturate(0.5 + 0.5 * (a - b) / k);
    return mix(b, a, h) + k * h * (1.0 - h);
}

static float3 shieldGround(float2 p, thread const ShieldRoom &r) {
    float2 uv = p / r.size;
    float3 c = r.paper.rgb;
    // Light falls in from above and is taken up by the paper before it reaches the middle.
    c = mix(c, r.tint.rgb, 0.05 * smoothstep(0.75, 0.0, distance(uv, float2(0.5, 1.12))));
    float band = exp(-pow((p.y - r.sweep - 0.10 * p.x) / 46.0, 2.0)) * r.sweeping;
    // A fine lattice is there all along. One sees it only where the light passes.
    float2 cell = fract(p / 11.0) - 0.5;
    float dot = 1.0 - smoothstep(0.55, 1.35, length(cell) * 11.0);
    // Around the glass the light stays a little longer. That is what it bends.
    float near = exp(-pow(distance(p, r.glass.xy) / max(1.0, r.glass.z * 2.1), 2.0)) * r.open * smoothstep(12.0, 40.0, r.glass.z);
    c = mix(c, r.tint.rgb, min(0.6, band * (0.09 + 0.38 * dot) + near * (0.08 + 0.34 * dot)));
    // The way to the service and back: a row of short strokes that move the way the words go.
    float x = abs(p.x - r.size.x * 0.5), from = r.way.x, to = r.way.y;
    float along = saturate((from - p.y) / max(1.0, from - to));
    float on = step(p.y, from) * step(to, p.y) * step(along, r.link);
    float stroke = smoothstep(0.30, 0.36, abs(fract((p.y - r.flow) / 13.0) - 0.5));
    c = mix(c, r.tint.rgb, on * stroke * (1.0 - smoothstep(0.7, 1.5, x)) * 0.62);
    return c;
}

[[ stitchable ]] half4 shieldRoom(float2 p, half4 own, float2 size, half4 paper, half4 tint, float2 sweep, float2 link, float2 node,
                                  float4 glass, float filled, float dark, device const float *lights, int count) {
    ShieldRoom r = { size, float4(paper), float4(tint), sweep.x, sweep.y, link.x, link.y, node, glass.xyz, glass.w };
    float3 c = shieldGround(p, r);
    float half_ = glass.z, open = glass.w;
    if (half_ > 0.5) {
        float2 q = (p - glass.xy) / float2(half_, half_ * 1.18);
        float d = shieldForm(q);
        // Shade below the glass, close and soft.
        float under = shieldForm(q - float2(0.0, 0.10));
        c *= 1.0 - open * (dark > 0.5 ? 0.30 : 0.075) * smoothstep(0.30, -0.10, under) * step(0.0, d);
        if (d < 0.03) {
            float2 e = float2(0.012, 0.0);
            float2 n = float2(shieldForm(q + e.xy) - shieldForm(q - e.xy), shieldForm(q + e.yx) - shieldForm(q - e.yx));
            n = normalize(n + 1e-5);
            // Thick at the rim and flat in the middle, as a cut stone.
            float rim = pow(saturate(1.0 + d / 0.34), 2.4);
            float2 bend = -n * rim * half_ * 0.55;
            float3 through = float3(shieldGround(p + bend * 1.10, r).r, shieldGround(p + bend, r).g, shieldGround(p + bend * 0.90, r).b);
            float3 body = mix(through, r.tint.rgb, 0.09 + 0.20 * filled * smoothstep(-0.9, 0.9, q.y));
            float lit = dot(n, normalize(float2(-0.45, -0.9)));
            // The rim catches a little light above and loses a little below. No line around it.
            body = mix(body, dark > 0.5 ? float3(1.0) : float3(1.0), rim * saturate(lit) * (dark > 0.5 ? 0.42 : 0.70));
            body = mix(body, r.tint.rgb * 0.35, rim * saturate(-lit) * 0.20);
            c = mix(c, body, open * smoothstep(0.03, -0.01, d));
        }
    }
    // What was true travels as small lights and stays in the glass: x, y, strength, radius.
    for (int i = 0; i + 3 < count; i += 4) {
        if (lights[i + 2] <= 0.0) continue;
        float g = distance(p, float2(lights[i], lights[i + 1])), w = lights[i + 3];
        float core = 1.0 - smoothstep(w * 0.7, w * 1.3, g);
        c = mix(c, r.tint.rgb, lights[i + 2] * max(core, 0.20 * exp(-pow(g / (w * 3.0), 2.0))));
    }
    // Above and below it runs out into the page.
    c = mix(r.paper.rgb, c, smoothstep(0.0, 26.0, p.y) * smoothstep(0.0, 44.0, size.y - p.y));
    return half4(half3(c), 1.0h) * own.a;
}

#include <metal_stdlib>
using namespace metal;

// Thousands of small blades, each one a copy of the blade in the mark. They gather into a picture, let go, and gather
// into the next one. A finger pushes them aside.
struct Grain { float4 place; float4 speed; float4 way; };          // speed.w: heat, way.w: its own number
struct Goal { float4 place; float4 way; float4 tint; };            // place.w: length, way.w: radius, tint.w: shine
struct Stage {
    float4x4 turn;
    float4 finger;      // xyz, strength
    float4 push;        // where the finger is going
    float4 paper;
    float2 size; float2 heart;
    float unit; float page; float step; float time;
    uint count; float still; float gather; float burst;
    float ceiling; float floor;
};

static float3 bend(float3 p, float t) {
    return float3(sin(p.y * 2.3 + t) - cos(p.z * 1.9 - t * 0.7), sin(p.z * 2.1 + t * 0.8) - cos(p.x * 2.4 + t), sin(p.x * 1.8 - t * 0.9) - cos(p.y * 2.2 + t * 0.6));
}

kernel void filingMove(device Grain *grains [[buffer(0)]], constant Goal *goals [[buffer(1)]], constant Stage &s [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    Grain g = grains[id];
    uint page = min(uint(s.page), 3u), next = min(page + 1, 3u);
    float own = g.way.w, part = s.page - float(page);
    // Each one leaves in its own moment, so a picture loosens before it is gone.
    float t = smoothstep(own * 0.42, own * 0.42 + 0.58, part);
    Goal a = goals[page * s.count + id], b = goals[next * s.count + id];
    float loose = sin(t * M_PI_F);
    float3 to = mix(a.place.xyz, b.place.xyz, t) + bend(mix(a.place.xyz, b.place.xyz, t) * 1.2 + own, s.time * 0.5) * loose * 0.34;
    float3 way = normalize(mix(a.way.xyz, b.way.xyz, t) + 1e-4);
    if (s.still > 0.5) {
        g.place.xyz = mix(a.place.xyz, b.place.xyz, step(0.5, part)); g.way.xyz = part < 0.5 ? a.way.xyz : b.way.xyz; g.speed = 0;
        grains[id] = g; return;
    }
    float3 pull = (to - g.place.xyz) * mix(20.0, 46.0, own) * s.gather;
    float3 speed = g.speed.xyz;
    // The finger works on what the eye sees, so its place is turned back into the picture's own space.
    float3 seen = (s.turn * float4(g.place.xyz, 0)).xyz, away = seen - s.finger.xyz;
    float near = exp(-dot(away.xy, away.xy) * 15.0) * s.finger.w;
    float3 shove = float3(normalize(away.xy + 1e-4) * 13.0, 5.0) * near + float3(s.push.xy, 0) * near * 7.0;
    pull += (transpose(s.turn) * float4(shove, 0)).xyz;
    pull += normalize(g.place.xyz + 1e-3) * s.burst * (18.0 + own * 40.0);
    speed += pull * s.step;
    speed *= exp(-s.step * mix(6.2, 8.4, own));
    g.place.xyz += speed * s.step;
    float fast = length(speed);
    // Fast ones point where they fly.
    way = normalize(mix(way, speed / max(fast, 1e-4), saturate(fast * 0.55 - 0.12)) + 1e-4);
    g.way.xyz = normalize(mix(g.way.xyz, way, 1 - exp(-s.step * 11.0)) + 1e-5);
    g.speed = float4(speed, mix(g.speed.w, saturate(fast * 0.5 + near * 0.8), 1 - exp(-s.step * (fast * 0.5 > g.speed.w ? 16.0 : 3.0))));
    grains[id] = g;
}

struct FilingOut { float4 position [[position]]; float2 local; float half_; float2 radii; float3 tint; float shine; float far; float2 side; };

vertex FilingOut filingVertex(uint corner [[vertex_id]], uint id [[instance_id]], constant Grain *grains [[buffer(0)]],
                              constant Goal *goals [[buffer(1)]], constant Stage &s [[buffer(2)]]) {
    Grain g = grains[id];
    uint page = min(uint(s.page), 3u), next = min(page + 1, 3u);
    float t = s.still > 0.5 ? step(0.5, s.page - float(page)) : smoothstep(g.way.w * 0.42, g.way.w * 0.42 + 0.58, s.page - float(page));
    Goal a = goals[page * s.count + id], b = goals[next * s.count + id];
    float reach = mix(a.place.w, b.place.w, t) * 0.5, thick = mix(a.way.w, b.way.w, t);
    float3 centre = (s.turn * float4(g.place.xyz, 0)).xyz, way = (s.turn * float4(g.way.xyz, 0)).xyz;
    const float eye = 4.6;
    float3 tail = centre - way * reach, tip = centre + way * reach;
    float2 p = tail.xy * eye / (eye - tail.z) * s.unit, q = tip.xy * eye / (eye - tip.z) * s.unit;
    float zoom = eye / (eye - centre.z) * s.unit;
    float2 along = q - p; float length_ = length(along);
    along = length_ > 0.01 ? along / length_ : float2(0, 1);
    float2 radii = max(float2(thick * 0.42, thick) * zoom, float2(0.28, 0.4));
    float half_ = length_ * 0.5;
    float2 k = float2(corner & 1 ? 1 : -1, corner & 2 ? 1 : -1) * float2(radii.y + 1.0, half_ + radii.y + 1.0);
    float2 across = float2(along.y, -along.x), screen = s.heart + ((p + q) * 0.5 + across * k.x + along * k.y) * float2(1, -1);
    FilingOut out;
    out.position = float4(screen.x / s.size.x * 2 - 1, 1 - screen.y / s.size.y * 2, saturate(0.5 - centre.z * 0.1), 1);
    out.local = k; out.half_ = half_; out.radii = radii; out.side = across;
    float4 tint = mix(a.tint, b.tint, t);
    float3 hot = float3(1.0, 0.62, 0.42);
    out.tint = mix(tint.rgb, hot, g.speed.w * 0.55);
    out.shine = tint.w;
    // The far side of a shape sinks into the page.
    out.far = saturate(-centre.z * 0.62 + 0.02) * 0.86;
    // The globe is solid: what is behind it cannot be seen.
    float globe = saturate(1 - abs(s.page - 2) * 2.5);
    out.far = max(out.far, globe * smoothstep(0.04, -0.06, centre.z) * smoothstep(0.86, 0.8, length(centre.xy)));
    // The words keep their own room.
    out.far = max(out.far, max(smoothstep(s.floor - 56, s.floor, screen.y), 1 - smoothstep(s.ceiling, s.ceiling + 40, screen.y)));
    return out;
}

fragment float4 filingFragment(FilingOut in [[stage_in]], constant Stage &s [[buffer(2)]]) {
    float t = saturate((in.local.y + in.half_) / max(0.001, 2 * in.half_)), radius = mix(in.radii.x, in.radii.y, t);
    float2 from = float2(in.local.x, in.local.y - clamp(in.local.y, -in.half_, in.half_));
    float d = length(from) - radius, a = saturate(0.5 - d);
    if (a < 0.02) discard_fragment();
    // A round stick, lit from above and a little to the left.
    float2 n = from / max(radius, 0.001);
    float3 normal = float3(in.side * n.x + float2(-in.side.y, in.side.x) * n.y, sqrt(max(0.0, 1 - dot(n, n))));
    float3 sun = normalize(float3(-0.42, 0.72, 0.62));
    float pale = step(0.5, s.paper.g), light = mix(0.66, 0.8, pale) + mix(0.42, 0.27, pale) * saturate(dot(normal, sun)), spark = pow(saturate(dot(normal, normalize(sun + float3(0, 0, 1)))), 26) * in.shine;
    float3 color = mix(in.tint * light + spark, s.paper.rgb, in.far);
    return float4(color, a);
}

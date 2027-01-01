#include <metal_stdlib>
using namespace metal;

// The planet of StarMesh. This device and all the others stand on its dark ground, and what they send crosses the air
// between them in low arcs. The planet has radius one.
struct Sky {
    float4x4 through;               // world to clip
    float4 eye, right, up, ahead;   // right.w and up.w: how wide the view opens, ahead.w: how far its middle is moved
    float4 me;                      // where this device stands, w: 1 when the network is on
    float4 size;                    // width, height, points to pixels, time
    float4 wave;                    // age of the search wave, its strength, warmth of the traffic, still
    float4 day;                     // how far the sun is up behind the edge, how dark it gets below, and from where to where
};
struct Thread { float4 a, b, tint, part; };     // a.w and b.w: height; part: from, to, width, kind
struct Craft { float4 place, tint, look; };     // place.w: size; tint.w: strength; look: phase, share, mind, chosen

static float grain(float2 p) { p = fract(p * float2(234.34, 435.345)); p += dot(p, p + 34.23); return fract(p.x * p.y); }
static float cloud(float3 p) {
    float sum = 0, by = 0.5;
    for (int i = 0; i < 4; i++) {
        float3 c = floor(p), f = fract(p); f = f * f * (3 - 2 * f);
        float n = 0;
        for (int k = 0; k < 8; k++) {
            float3 o = float3(k & 1, (k >> 1) & 1, k >> 2), w = mix(1 - f, f, o);
            float3 q = c + o; n += w.x * w.y * w.z * grain(q.xy + q.z * 17.13);
        }
        sum += n * by; p = p * 2.13 + 3.1; by *= 0.5;
    }
    return sum;
}
// How much of a point is seen past the planet.
static float seen(float3 p, float3 eye) {
    float3 d = p - eye; float far = length(d); d /= far;
    float b = dot(eye, d), h = b * b - dot(eye, eye) + 1;
    if (h <= 0) return 1;
    float t = -b - sqrt(h);
    return t > far - 0.012 ? 1 : 0.0;
}

struct Full { float4 at [[position]]; float2 uv; };
vertex Full skyFull(uint id [[vertex_id]]) { float2 p = float2((id << 1) & 2, id & 2); return { float4(p * 2 - 1, 1, 1), p * 2 - 1 }; }
fragment float4 skyBack(Full in [[stage_in]], constant Sky &s [[buffer(0)]]) {
    float3 d = normalize(s.ahead.xyz + s.right.xyz * (in.uv.x - s.ahead.w) * s.right.w + s.up.xyz * in.uv.y * s.up.w), o = s.eye.xyz;
    float b = dot(o, d), c = dot(o, o) - 1, h = b * b - c;
    float near = length(o - d * b);                 // how close the look passes to the middle of the planet
    float3 at = o - d * b;
    float3 sun = normalize(float3(-0.35, 0.86, -0.62));
    float side = saturate(dot(normalize(at), sun) * 0.62 + 0.42); side *= side;
    float on = s.me.w;
    float3 ember = float3(0.93, 0.40, 0.22), deep = float3(0.40, 0.13, 0.09), color = float3(0.0022, 0.0020, 0.0022);
    // Stars, still and few.
    if (h < 0) {
        float2 g = float2(atan2(d.x, -d.z) * 46, asin(d.y) * 46), cell = floor(g);
        float r = grain(cell);
        if (r > 0.86) {
            float2 spot = float2(grain(cell + 3.7), grain(cell + 9.1)) * 0.7 + 0.15;
            float far = length(fract(g) - spot), size = mix(0.035, 0.09, grain(cell + 5.5));
            float blink = s.wave.w > 0.5 ? 1 : 0.82 + 0.18 * sin(s.size.w * (0.4 + r) + r * 90);
            color += mix(float3(1.0, 0.86, 0.76), float3(0.86, 0.90, 1.0), grain(cell + 1.3)) * smoothstep(size, 0, far) * pow((r - 0.86) / 0.14, 3.0) * 0.8 * blink;
        }
        float rise = near - 1;
        float air = exp(-rise * 34), wide = exp(-rise * 9.5);
        color += (ember * air * 0.62 + deep * wide * 0.22) * side * mix(0.42, 1.0, on);
        color += float3(1.0, 0.80, 0.66) * exp(-rise * 150) * side * side * 0.95 * mix(0.5, 1.0, on);
        // The sun comes up while the internet really goes through another device.
        if (s.day.x > 0) { float far = length(float2((in.uv.x - s.ahead.w) * s.right.w * 1.5, rise * 2.2)); color += (float3(1.0, 0.80, 0.62) * exp(-far * 13) * 1.9 + ember * exp(-far * 4.2) * 0.55) * s.day.x * s.day.x + ember * air * 0.5 * s.day.x; }
    } else {
        float t = -b - sqrt(h);
        float3 n = o + d * t;
        float rim = pow(1 - saturate(dot(n, -d)), 3.2);
        float land = smoothstep(0.47, 0.60, cloud(n * 2.3 + 4.0));
        color = mix(float3(0.0026, 0.0023, 0.0023), float3(0.0088, 0.0070, 0.0064), land);
        // A lattice of small points, evenly far from each other.
        float lat = asin(n.y), rows = 104, row = floor(lat / M_PI_F * rows * 1.0);
        float mid = (row + 0.5) / rows * M_PI_F, many = max(6.0, floor(2 * rows * cos(mid)));
        float lon = atan2(n.x, n.z) / (2 * M_PI_F) * many + (int(row) & 1) * 0.5;
        float2 q = float2((fract(lon) - 0.5) * cos(mid) * 2 * rows / many, lat / M_PI_F * rows - row - 0.5);
        float px = fwidth(lat) / M_PI_F * rows, dot1 = 1 - smoothstep(0.105 - px, 0.105 + px, length(q));
        float away = acos(clamp(dot(n, s.me.xyz), -1.0, 1.0));
        float dots = mix(0.012, 0.15, land) * (0.35 + 0.65 * exp(-away * away * 1.4));
        float ring = 0;
        if (s.wave.y > 0) { float r = s.wave.x * 1.9, w = away - r; ring = (w < 0 ? exp(w * 5.5) : exp(-w * 60)) * (1 - s.wave.x) * s.wave.y; }
        color += dot1 * (float3(0.92, 0.80, 0.72) * dots + ember * ring * 1.15) * mix(0.45, 1.0, on) * (1 - rim * 0.6);
        color += ember * ring * 0.016;
        color += (ember * rim * 0.42 + float3(1.0, 0.72, 0.56) * pow(rim, 5) * 0.6) * side * mix(0.42, 1.0, on);
        // The ground is lit where this device stands.
        color += ember * (exp(-away * away * 260) * 0.34 + exp(-away * away * 34) * 0.045) * (1 + s.wave.z) * on;
    }
    color = mix(color, float3(0.0022, 0.0020, 0.0022), s.day.y * smoothstep(s.day.z, s.day.w, 0.5 - in.uv.y * 0.5));
    color = 1 - exp(-color * 1.35);
    color = pow(color, float3(1 / 2.2)) + (grain(in.at.xy + fract(s.size.w)) - 0.5) / 255.0;
    return float4(color, 1);
}

struct Line { float4 at [[position]]; float3 place; float4 tint; float2 uv; float4 part; };
static float3 along(Thread l, float t, float3 me) {
    if (l.part.w > 2.5) {       // a circle around this device: a.x how far, a.w how high
        float3 x = normalize(cross(me, abs(me.y) < 0.9 ? float3(0, 1, 0) : float3(1, 0, 0))), y = cross(me, x);
        float turn = t * 2 * M_PI_F;
        return (me * cos(l.a.x) + (x * cos(turn) + y * sin(turn)) * sin(l.a.x)) * l.a.w;
    }
    float3 a = l.a.xyz, b = l.b.xyz;
    if (t <= 0) return a * l.a.w;
    if (t >= 1) return b * l.b.w;
    // Work in the great circle's tangent basis. Dividing by sin(angle) at
    // coincident or opposite endpoints used to send the arc across the sky.
    float cosine = clamp(dot(a, b), -1.0, 1.0);
    float3 tangent = b - a * cosine;
    float sine = length(tangent), angle = atan2(sine, cosine);
    float3 axis = sine > 1e-5 ? tangent / sine : normalize(cross(a, abs(a.y) < 0.9 ? float3(0,1,0) : float3(1,0,0)));
    float3 way = a * cos(t * angle) + axis * sin(t * angle);
    return way * (mix(l.a.w, l.b.w, smoothstep(0.0, 1.0, t)) + sin(t * M_PI_F) * angle * 0.24);
}
vertex Line skyLine(uint id [[vertex_id]], uint one [[instance_id]], constant Sky &s [[buffer(0)]], constant Thread *lines [[buffer(1)]], constant float &steps [[buffer(2)]]) {
    Thread l = lines[one];
    float u = float(id >> 1) / steps, side = (id & 1) ? 1 : -1, t = mix(l.part.x, l.part.y, u);
    float step = t < 0.996 ? 0.004 : -0.004;
    float3 p = along(l, t, s.me.xyz), q = along(l, t + step, s.me.xyz);
    float4 a = s.through * float4(p, 1), b = s.through * float4(q, 1);
    float2 way = (b.xy * a.w - a.xy * b.w) * s.size.xy * sign(step);
    way = length(way) < 1e-5 ? float2(1, 0) : normalize(way);
    float width = l.part.z * s.size.z * clamp(3.0 / max(a.w, 0.05), 0.6, 1.8);
    a.xy += float2(-way.y, way.x) * side * width / s.size.xy * a.w * 2;
    return { a, p, l.tint, float2(u, side), l.part };
}
fragment float4 skyLineInk(Line in [[stage_in]], constant Sky &s [[buffer(0)]]) {
    float across = abs(in.uv.y), core = exp(-across * across * 60), glow = exp(-across * across * 5) * (1 - across);
    float shape = core + glow * 0.28;
    if (in.part.w > 2.5) shape = core * 0.8;                                    // circle
    else if (in.part.w > 1.5) { float t = in.uv.x; shape *= t * t * t; shape += core * smoothstep(0.93, 1.0, t) * 2.2; }   // light, brightest in front
    else if (in.part.w > 0.5) shape *= smoothstep(0.35, 0.5, abs(fract(in.uv.x * 26) - 0.5) * 2);       // Bluetooth: thin and broken
    shape *= seen(in.place, s.eye.xyz) * in.tint.w;
    return float4(in.tint.rgb * shape, 0);
}

struct Body { float4 at [[position]]; float2 uv, flat; float4 tint, look; float hidden; };
vertex Body skyCraft(uint id [[vertex_id]], uint one [[instance_id]], constant Sky &s [[buffer(0)]], constant Craft *crafts [[buffer(1)]]) {
    Craft c = crafts[one];
    float2 uv = float2(id & 1, id >> 1) * 2 - 1;
    float4 at = s.through * float4(c.place.xyz, 1);
    float size = c.place.w * s.size.z * clamp(3.0 / at.w, 0.55, 1.7);
    // How round marks on the ground look from here: the square of the picture is turned back onto the planet.
    float3 n = normalize(c.place.xyz), look = normalize(c.place.xyz - s.eye.xyz);
    float3 x = normalize(cross(look, s.up.xyz)), y = cross(x, look);
    float2 lean = float2(dot(n, x), dot(n, y)); float face = max(0.16, -dot(n, look)), tip = max(length(lean), 1e-4);
    float2 way = lean / tip, off = uv; off += way * dot(uv, way) * (1 / face - 1);
    at.xy += uv * size / s.size.xy * at.w * 2;
    return { at, uv, off, c.tint, c.look, seen(c.place.xyz, s.eye.xyz) };
}
fragment float4 skyCraftInk(Body in [[stage_in]], constant Sky &s [[buffer(0)]]) {
    float2 p = in.uv * 0.78, g = in.flat * 0.78; float far = length(p), on = length(g), px = fwidth(p.x), pg = max(fwidth(g.x), fwidth(g.y));
    float edge = smoothstep(0.78, 0.62, max(abs(p.x), abs(p.y)));
    bool mine = in.look.x < -1;
    // Light that lies on the ground, and the lamp that stands in the middle of it.
    float3 color = in.tint.rgb * exp(-on * on * (mine ? 11 : 20)) * 0.42;
    color += in.tint.rgb * smoothstep(pg * 1.7, 0, abs(on - (mine ? 0.24 : 0.17))) * 0.85;
    if (!mine) color += in.tint.rgb * smoothstep(0.17, 0.165, on) * 0.10;
    color += mix(in.tint.rgb, float3(1.0, 0.94, 0.90), mine ? 0.9 : 0.75) * (smoothstep(px, -px, far - (mine ? 0.062 : 0.045)) + exp(-far * far * 240) * 0.5);
    if (!mine) {
        if (in.look.y > 0.5) { float turn = atan2(g.y, g.x) / (2 * M_PI_F) * 12; color += in.tint.rgb * smoothstep(pg * 1.7, 0, abs(on - 0.29)) * smoothstep(0.18, 0.26, abs(fract(turn) - 0.5)) * 0.8; }  // it has things to share: a broken circle
        if (in.look.z > 0.5) color += float3(1.0, 0.90, 0.80) * exp(-far * far * 60) * 0.75;    // it lends a model: a brighter lamp
        if (in.look.x > 0.5) color += in.tint.rgb * (exp(-abs(p.x) * 46) * smoothstep(-0.02, 0.10, -p.y * 1.0) * exp(p.y * 4.5)) * 0.9;    // it has a way out to the internet: a beam upwards
        if (in.look.w > 0.5) color += float3(1) * smoothstep(pg * 2.2, 0, abs(on - 0.42)) * 0.85;
    }
    return float4(color * edge * in.tint.w * in.hidden, 0);
}

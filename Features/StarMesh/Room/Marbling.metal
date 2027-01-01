#include <metal_stdlib>
using namespace metal;

/// One move of the marbler: a drop of ink let fall on the bath, or a tool drawn through it.
struct MarbleMove { float4 a; float4 b; };
struct MarbleSheet { float4 inks[8]; float2 span; float count; float shade; float4 light; };

/// Where a point of the finished sheet was before each move, followed back to the drop that first coloured it.
/// Drops push what is there aside without squeezing it, so the pattern stays as crisp as real ink on water.
static float3 marbleInk(float2 p,constant MarbleMove *moves,constant MarbleSheet &sheet) {
    for (int i = int(sheet.count) - 1; i >= 0; i--) {
        float4 a = moves[i].a, b = moves[i].b; int kind = int(a.x);
        if (kind == 0) { // drop: centre, radius, ink
            float2 d = p - a.yz; float far = dot(d,d), r = b.x * b.x;
            if (far < r) return sheet.inks[int(b.y)].rgb;
            p = a.yz + d * sqrt(1 - r / far);
        } else if (kind == 1) { // comb: direction, spacing, pull, offset, softness, back and forth
            float2 along = float2(cos(a.y),sin(a.y)), across = float2(-along.y,along.x);
            float s = (dot(p,across) + b.x) / a.z, tooth = floor(s + 0.5), d = abs(s - tooth) * a.z;
            // Teeth that go there and back leave the ink between them where it was.
            float pull = b.z > 0.5 ? cos(s * 3.14159265) * mix(1.0,b.y / (b.y + d),0.55) : b.y / (b.y + d);
            p -= along * a.w * pull;
        } else if (kind == 2) { // wave: direction, length, height, phase
            float2 along = float2(cos(a.y),sin(a.y)), across = float2(-along.y,along.x);
            p -= along * a.w * sin(dot(p,across) * 6.28318 / a.z + b.x);
        } else if (kind == 3) { // curls in rows: cell, turn, reach, offset
            float2 cell = float2(a.y,a.z), q = p + b.yz; float row = floor(q.y / cell.y); q.x += fmod(abs(row),2.0) * cell.x * 0.5;
            float2 mid = (floor(q / cell) + 0.5) * cell, d = q - mid; float r = length(d) / b.x;
            if (r < 1) { float t = -a.w * (1 - r) * (1 - r) * (1 + 2 * r), c = cos(t), n = sin(t); p += float2(c * d.x - n * d.y,n * d.x + c * d.y) - d; }
        } else { // one stir around a point: centre, turn, reach
            float2 d = p - a.yz; float r = length(d), t = -a.w * exp(-r * r / (b.x * b.x)), c = cos(t), n = sin(t);
            p = a.yz + float2(c * d.x - n * d.y,n * d.x + c * d.y);
        }
    }
    return sheet.inks[0].rgb;
}
static float marbleHash(float2 p) { p = fract(p * float2(123.34,456.21)); p += dot(p,p + 45.32); return fract(p.x * p.y); }

kernel void marbleSheet(texture2d<float,access::write> out [[texture(0)]],constant MarbleMove *moves [[buffer(0)]],constant MarbleSheet &sheet [[buffer(1)]],uint2 at [[thread_position_in_grid]]) {
    if (at.x >= out.get_width() || at.y >= out.get_height()) return;
    float one = sheet.span.x / float(out.get_width()); float3 sum = 0;
    for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++) sum += marbleInk((float2(at) + (float2(x,y) + 0.5) / 4) * one,moves,sheet);
    float3 c = sum / 16;
    // The sheet was drawn over a rippling bath: soft bands, lighter and darker, as Spanish papers have them.
    float2 p = float2(at) * one, n = float2(cos(sheet.light.x),sin(sheet.light.x));
    float band = sin(dot(p,n) * sheet.light.y + 0.9 * sin(dot(p,float2(-n.y,n.x)) * sheet.light.z + sheet.light.w));
    c *= 1 + sheet.shade * band;
    c += (marbleHash(float2(at) + 0.5) - 0.5) * 0.022;
    out.write(float4(saturate(c),1),at);
}

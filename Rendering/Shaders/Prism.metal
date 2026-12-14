#include <metal_stdlib>
using namespace metal;

vertex float4 prismVertex(uint vertexID [[vertex_id]]) {
    constexpr float2 triangle[] = { {-1,-1}, {3,-1}, {-1,3} };
    return float4(triangle[vertexID],0,1);
}

// Work in points so the glass lip has the same thickness at every scale.
// Three refraction indices separate the channels only near the curved edge.
fragment float4 prismEdge(float4 point [[position]],
                          constant float4& lens [[buffer(0)]],
                          constant float2& scale [[buffer(1)]],
                          texture2d<float> scene [[texture(0)]]) {
    float2 p = point.xy * scale + float2(0,lens.z-20.0);
    float x = p.x / lens.x * 2.0 - 1.0;
    float d = p.y - lens.z - lens.w*x*x;
    if (d < -19 || d > 39) discard_fragment();
    float2 normal = normalize(float2(-4*lens.w*x/lens.x,1));
    float bend = exp(-abs(d-3)*0.059);
    float2 uv = p/lens.xy;
    float2 offset = normal*(22.0*bend - 5.0*exp(-abs(d-26)*0.085))/lens.xy;
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 color = float3(scene.sample(s,uv+offset*1.12).r,
                          scene.sample(s,uv+offset).g,
                          scene.sample(s,uv+offset*0.88).b);
    float t = clamp(0.5 + 0.48*sin(6*x),0.0,1.0);
    float3 film = mix(float3(0.69,0.31,0.48),float3(0.82,0.56,0.43),t);
    float crest = exp(-abs(d-0.8)*0.91);
    float reflection = exp(-abs(d-10.0)*0.24);
    // Darken the far side of the glass before mixing the specular reflection.
    // Additive white bands would clip on light pages and flare on dark pages.
    float luminance = dot(color,float3(0.2126,0.7152,0.0722));
    float transmission = mix(0.84,0.36,smoothstep(-7.0,14.0,d));
    color = mix(film,color,transmission);
    float3 glint = mix(float3(0.94,0.76,0.85),float3(1.0,0.91,0.78),t);
    color = mix(color,glint,crest*0.72 + reflection*0.21);
    float alpha = smoothstep(-19.0,-3.0,d)*(1.0-smoothstep(3.0,39.0,d));
    alpha *= mix(0.87,0.65,luminance);
    return float4(color*alpha,alpha);
}

struct ChatGrain {
    float4 position [[position]];
    float size [[point_size]];
    float4 ink;
};

vertex ChatGrain chatGrainVertex(uint id [[vertex_id]], texture2d<float> photo [[texture(0)]],
                                  constant float4 &geometry [[buffer(0)]], constant float4 &clock [[buffer(1)]]) {
    float pitch = clock.y;
    uint columns = uint(ceil(geometry.x / pitch));
    float2 p = (float2(id % columns, id / columns) + 0.5) * pitch;
    constexpr sampler sampling(filter::linear, address::clamp_to_edge);
    float4 ink = photo.sample(sampling, p / geometry.xy, level(0));
    uint seed = id * 747796405u + 2891336453u;
    seed = ((seed >> ((seed >> 28u) + 4u)) ^ seed) * 277803737u;
    float2 noise = float2(seed & 65535u, seed >> 16u) / 65535.;
    float wave = sin(p.y * .085 + sin(p.x * .04)) + .55 * cos(p.y * .19 + p.x * .08);
    float age = clock.x - (.36 * p.x / geometry.x + .05 * wave + .095 * noise.x);
    float life = .68 + .28 * noise.y + .06 * wave;
    float t = saturate(age / life);
    float2 loosen = sin(clock.x * float2(69,83) + noise * 6.28) * .46;
    p += loosen * smoothstep(-.05,.01,age) * (1 - smoothstep(.02,.2,age));
    float2 burst = (noise - .5) * float2(52,48);
    float2 air = float2(32 + wave * 15, -52 + 17 * sin(p.x*.05 + t*4));
    p += burst * (1 - exp(-4*t)) + air * t + float2(sin(t*6 + p.y*.1),cos(t*5 + p.x*.07))*t*12;
    float2 ndc = (p + geometry.zw) / (geometry.xy + geometry.zw * 2) * 2 - 1;
    return {float4(ndc.x,-ndc.y,0,1), max(1., pitch * clock.z * (1.02 - .79*t)), ink * (1 - smoothstep(.39,1.,t))};
}
fragment float4 chatGrainFragment(ChatGrain grain [[stage_in]]) { return grain.ink; }

// Local coordinates in portrait radii. Blend the underside of the status
// cutout with the moving crown. Draw only the connecting film.
fragment half4 profileBridge(float4 point [[position]], constant float4 &args [[buffer(0)]]) {
    float2 q = point.xy * args.x - float2(2, 1);
    float progress = args.z;
    float pull = sin(progress * M_PI_F);
    float radius = pow(max(0.001,1-progress),0.52);
    float2 scale = float2(radius);
    float2 uv = (q-float2(0,args.y))/scale;
    float crown = (length(uv)-0.77)*radius;
    float lip = length(float2(max(abs(q.x)-0.77,0.0),q.y))-0.51;
    float k = 0.16 + (0.62 + args.w) * pull;
    float h = saturate(0.5+0.5*(crown-lip)/k);
    float d = mix(crown,lip,h)-k*h*(1-h);
    float alpha = 1-smoothstep(-args.x,args.x,d);
    alpha *= smoothstep(0.17,0.38,progress)*(1-smoothstep(0.79,1.0,progress));
    return half4(0,0,0,half(alpha));
}

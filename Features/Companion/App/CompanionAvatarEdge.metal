#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// A variable-width filter on the scroll viewport. Sample premultiplied
// alpha so a moving image never picks up a dark border at its silhouette.
[[ stitchable ]] half4 companionAvatarEdge(float2 p, SwiftUI::Layer layer, float2 limits) {
    float edge=min(p.x-limits.x, limits.y-p.x);
    half4 center=layer.sample(p);
    if (edge>=22.f) return center;
    float width=1.f-smoothstep(0.f,22.f,edge);
    half4 sum=4.h*center;
    constexpr float2 taps[]={{1,0},{0,1},{.707,.707},{-.707,.707}};
    for (float2 tap:taps) {
        float2 d=tap*width*4.5f;
        sum+=layer.sample(p+d)+layer.sample(p-d);
        sum+=.5h*(layer.sample(p+d*2.f)+layer.sample(p-d*2.f));
    }
    return sum*half(smoothstep(0.f,19.f,edge)/16.f);
}

// Light that behaves like ink in water. The domain is folded through itself
// twice, so colours stretch into each other instead of sliding past. A wide
// well in the middle keeps the portrait and its ring on true black.
static float auraHash(float2 p) {
    p=fract(p*float2(123.34,456.21));
    p+=dot(p,p+45.32);
    return fract(p.x*p.y);
}
static float auraNoise(float2 p) {
    float2 cell=floor(p), u=fract(p);
    u=u*u*u*(u*(u*6.-15.)+10.);
    return mix(mix(auraHash(cell),auraHash(cell+float2(1,0)),u.x),
               mix(auraHash(cell+float2(0,1)),auraHash(cell+1.),u.x),u.y);
}
static float auraFlow(float2 p) {
    return .66*auraNoise(p)+.34*auraNoise(p*2.03+float2(17.1,9.2));
}

[[ stitchable ]] half4 companionLiquidAura(float2 position, half4 base, float2 size, float time, half4 first, half4 second) {
    float aspect=size.x/max(1.f,size.y);
    float2 uv=position/max(size,1.f), p=float2((uv.x-.5f)*aspect,uv.y-.5f);
    float t=time*.17f;
    float2 q=float2(auraFlow(p*2.1f+float2(0.f,t)),auraFlow(p*2.1f+float2(5.2f,1.3f-t*.8f)));
    float2 r=float2(auraFlow(p*1.7f+2.6f*q+float2(1.7f+.55f*t,9.2f)),auraFlow(p*1.7f+2.6f*q+float2(8.3f,2.8f-.47f*t)));
    float stream=auraFlow(p*1.5f+2.3f*r);
    // Distance to the glass, bent by the current so no edge reads as a frame.
    float2 side=float2(.5f*aspect-abs(p.x),.5f-abs(p.y));
    float edge=min(side.x*1.05f,side.y*.82f)+.17f*(r.x-.5f)+.06f*(q.y-.5f);
    float pool=exp(-max(0.f,edge+.035f)*13.5f);
    // Three tides travel around the border. Elsewhere the glass stays dark.
    float angle=atan2(p.y*.62f,p.x);
    float tide=.5f+.30f*sin(angle+.52f*time+2.2f*(q.x-.5f))+.20f*sin(2.f*angle-.37f*time+1.8f+3.f*(r.y-.5f));
    float breath=.90f+.10f*sin(.61f*time);
    float light=pool*smoothstep(.18f,.92f,tide)*(.40f+1.15f*smoothstep(.32f,.70f,stream))*breath;
    float hue=smoothstep(.36f,.64f,.55f*r.y+.45f*(.5f+.5f*sin(angle*1.f-.23f*time+.9f)));
    float3 color=mix(float3(first.rgb),float3(second.rgb),hue);
    // Where the two meet the light is a little whiter, like a lit filament.
    float seam=exp(-38.f*(hue-.5f)*(hue-.5f))*smoothstep(.48f,.72f,stream);
    float3 glow=color*light*.60f+(color*.55f+.16f)*seam*light*.30f;
    float well=smoothstep(.16f,.46f,length(float2(p.x/max(.35f,aspect)*.62f,p.y)));
    glow*=well;
    // Stationary grain hides banding in the long dark falloff.
    glow+=(auraHash(floor(position*2.f))-.5f)/255.f*step(.001f,light);
    return half4(half3(max(0.f,glow)),1.h);
}

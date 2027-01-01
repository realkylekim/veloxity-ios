#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float workHash(float2 p) {
    p=fract(p*float2(123.34,456.21));
    p+=dot(p,p+45.32);
    return fract(p.x*p.y);
}
static float workNoise(float2 p) {
    float2 cell=floor(p), u=fract(p);
    u=u*u*(3.-2.*u);
    return mix(mix(workHash(cell),workHash(cell+float2(1,0)),u.x),
               mix(workHash(cell+float2(0,1)),workHash(cell+1.),u.x),u.y);
}
static float workCloud(float2 p) {
    return .62*workNoise(p)+.27*workNoise(p*2.03+7.1)+.11*workNoise(p*4.1+3.7);
}

// Where wet paint has been pushed to. The waiting field and the arriving
// picture use the same strokes, so one becomes the other without a cut.
struct WorkPaint { float2 push; float2 stroke; float body; };
static WorkPaint workPaint(float2 uv, float time) {
    float2 p=uv*1.75;
    float2 a=float2(workCloud(p+float2(.050,.031)*time),workCloud(p+float2(5.2,1.3)-float2(.037,.046)*time));
    float2 b=float2(workCloud(p+2.6*a+float2(1.7,9.2)+float2(.061,-.022)*time),
                    workCloud(p+2.6*a+float2(8.3,2.8)-float2(.029,.054)*time));
    WorkPaint paint;
    paint.push=b-.5;
    paint.stroke=p+2.9*b;
    paint.body=workCloud(paint.stroke);
    return paint;
}

static float3 workColor(WorkPaint paint, float3 accent, float dark) {
    // Four pigments: the paper, the person's accent, a cool shade and a warm light.
    float3 paper=mix(float3(.925,.925,.915),float3(.150,.150,.158),dark);
    float3 shade=mix(float3(.690,.745,.790),float3(.120,.180,.235),dark);
    float3 glow=mix(float3(.990,.935,.840),float3(.930,.780,.610),dark);
    float3 color=mix(paper,shade,smoothstep(.36,.60,paint.push.x+.52));
    color=mix(color,accent,smoothstep(.43,.63,paint.body)*mix(.80,.88,dark));
    color=mix(color,glow,smoothstep(.60,.74,paint.push.y+.5)*mix(.85,.62,dark));
    // Bristle marks follow the stroke, with light along one side of each.
    float2 grain=float2(paint.stroke.x*2.2,paint.stroke.y*38.);
    float hair=workNoise(grain), beside=workNoise(grain+float2(0,.55));
    float fine=workNoise(float2(paint.stroke.x*5.,paint.stroke.y*96.));
    color*=1.+(hair-.5)*.17+(fine-.5)*.09;
    color+=(hair-beside)*mix(.085,.060,dark);
    return saturate(color);
}

// A picture that is still being made: paint, moving slowly.
[[ stitchable ]] half4 imageWork(float2 position, half4 base, float2 size, float time, float dark, half4 accent) {
    float2 uv=position/max(size,1.);
    return half4(half3(workColor(workPaint(uv,time),float3(accent.rgb),dark)),1.)*base.a;
}

// The finished picture arrives as the paint takes its colors, then draws every
// stroke back to where it belongs. `reveal` runs 0...1 and ends on the picture itself.
[[ stitchable ]] half4 imageSettle(float2 position, SwiftUI::Layer layer, float2 size, float time, float dark, half4 accent, float reveal) {
    float2 uv=position/max(size,1.);
    half4 picture=layer.sample(position);
    if (reveal>=.999) return picture;
    WorkPaint paint=workPaint(uv,time);
    float loose=1.-smoothstep(.12,1.,reveal);
    loose*=loose;
    float2 push=paint.push*size*.62*loose;
    // Pull color along the stroke, so what arrives first is brushwork.
    float2 along=float2(-paint.push.y,paint.push.x);
    along/=max(length(along),.001);
    half4 drawn=0.;
    for (int i=-3;i<=3;++i) {
        float2 at=position+push+along*float(i)*size.x*.020*loose;
        at=clamp(at,float2(1.),size-1.);
        drawn+=layer.sample(at);
    }
    drawn/=7.;
    float hair=workNoise(float2(paint.stroke.x*2.2,paint.stroke.y*38.));
    drawn.rgb*=half(1.+(hair-.5)*.22*loose);
    // The picture soaks in where the paint is thickest first.
    float soak=smoothstep(0.,.30,reveal*1.25-.32*(1.-paint.body)+.02);
    half3 wet=half3(workColor(paint,float3(accent.rgb),dark));
    half4 color=mix(half4(wet,1.),drawn,half(soak));
    return mix(color,picture,half(smoothstep(.80,1.,reveal)));
}

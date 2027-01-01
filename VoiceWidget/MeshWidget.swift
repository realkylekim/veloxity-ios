import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private typealias Now = MeshActivityAttributes.ContentState
private let ember = Color(red:0.906,green:0.439,blue:0.306)

private func say(_ key:String) -> String { L10n.string(key,table:.mesh) }
private extension Now {
    /// What is true right now. When iOS has stopped the app, nothing newer is known.
    func title(_ stale:Bool) -> String {
        if stale { return say("Paused by iOS") }
        switch phase {
        case .saving: return say("Paused to save battery")
        case .hot: return say("Paused to cool down")
        case .looking: return say("Looking for devices nearby")
        case .linked: return near == 1 ? say("1 device nearby") : String(format:say("%lld devices nearby"),locale:.current,near)
        }
    }
    func detail(_ stale:Bool) -> String {
        if stale { return say("Open Veloxity to go on.") }
        if let part { return String(format:say("Receiving, %@"),part.formatted(.percent.precision(.fractionLength(0)))) }
        if unread > 0 { return unread == 1 ? say("1 new message") : String(format:say("%lld new messages"),locale:.current,unread) }
        return "StarMesh"
    }
    func runs(_ stale:Bool) -> Bool { !stale && (phase == .looking || phase == .linked) }
}

/// The edge of the planet with this device on it, and one light on the ground for each device that is really near.
private struct MeshLand:View {
    let near:Int, lit:Bool
    /// The planet is much wider than the picture, so only its upper edge is seen.
    private static let places:[(CGFloat,CGFloat)] = [(-0.24,0.30),(0.22,0.24),(-0.40,0.52),(0.36,0.50),(-0.11,0.62),(0.12,0.70),(-0.33,0.84),(0.28,0.86)]
    var body:some View {
        Canvas { ink,size in
            let wide = size.width * 1.5, edge = CGRect(x:(size.width - wide) / 2,y:size.height * 0.16,width:wide,height:wide), planet = Path(ellipseIn:edge)
            var glow = ink; glow.addFilter(.blur(radius:9)); glow.stroke(planet,with:.color(ember.opacity(lit ? 0.75 : 0.25)),lineWidth:9)
            ink.fill(planet,with:.linearGradient(Gradient(colors:[Color(red:0.15,green:0.10,blue:0.085),Color(red:0.055,green:0.05,blue:0.05)]),startPoint:CGPoint(x:0,y:edge.minY),endPoint:CGPoint(x:0,y:size.height)))
            ink.stroke(planet,with:.color(Color(red:1,green:0.82,blue:0.73).opacity(lit ? 0.85 : 0.35)),lineWidth:1)
            func ground(_ x:CGFloat,_ down:CGFloat) -> CGPoint {
                let r = wide / 2, off = x * size.width, top = edge.midY - sqrt(max(0,r * r - off * off))
                return CGPoint(x:edge.midX + off,y:top + (size.height - top) * down)
            }
            let me = ground(0,0.34)
            if lit {
                let dawn = CGPoint(x:me.x,y:edge.minY)
                ink.fill(planet,with:.radialGradient(Gradient(colors:[ember.opacity(0.38),ember.opacity(0.06),.clear]),center:dawn,startRadius:0,endRadius:size.width * 0.34))
                ink.stroke(planet,with:.linearGradient(Gradient(colors:[.clear,ember,.white,ember,.clear]),startPoint:CGPoint(x:0,y:0),endPoint:CGPoint(x:size.width,y:0)),lineWidth:1.35)
            }
            for (x,down) in Self.places.prefix(near) {
                let at = ground(x,down); var line = Path(); line.move(to:me); line.addQuadCurve(to:at,control:CGPoint(x:(me.x + at.x) / 2,y:min(me.y,at.y) - abs(at.x - me.x) * 0.22))
                ink.stroke(line,with:.color(ember.opacity(0.75)),lineWidth:1.2); lamp(ink,at,2.4,.white)
            }
            lamp(ink,me,3.4,lit ? ember : .gray)
        }.clipped().id([near,lit ? 1 : 0]).transition(.opacity)
            .animation(.easeOut(duration:0.8),value:near).animation(.easeInOut(duration:0.8),value:lit)
            .accessibilityHidden(true)
    }
    private func lamp(_ ink:GraphicsContext,_ at:CGPoint,_ r:CGFloat,_ tint:Color) {
        let halo = CGRect(x:at.x - 5*r,y:at.y - 5*r,width:10*r,height:10*r)
        ink.fill(Path(ellipseIn:halo),with:.radialGradient(Gradient(colors:[tint.opacity(0.92),tint.opacity(0.24),.clear]),center:at,startRadius:r,endRadius:5*r))
        ink.stroke(Path(ellipseIn:CGRect(x:at.x - r * 3,y:at.y - r * 1.7,width:r * 6,height:r * 3.4)),with:.color(tint.opacity(0.7)),lineWidth:1)
        ink.fill(Path(ellipseIn:CGRect(x:at.x - r,y:at.y - r,width:r * 2,height:r * 2)),with:.color(tint == .white ? .white : Color(red:1,green:0.93,blue:0.89)))
    }
}
/// The same, small enough for the Dynamic Island: a horizon and one light on it.
private struct MeshSign:View {
    let lit:Bool
    var body:some View {
        Canvas { ink,size in
            let w = size.width, edge = CGRect(x:-w * 0.18,y:w * 0.46,width:w * 1.36,height:w * 1.36)
            ink.clip(to:Path(ellipseIn:CGRect(origin:.zero,size:size)))
            ink.fill(Path(ellipseIn:edge),with:.color(ember.opacity(lit ? 0.35 : 0.15))); ink.stroke(Path(ellipseIn:edge),with:.color(lit ? ember : .gray),lineWidth:1.6)
            ink.fill(Path(ellipseIn:CGRect(x:w * 0.38,y:w * 0.34,width:w * 0.24,height:w * 0.24)),with:.color(lit ? .white : .gray))
        }.frame(width:22,height:22).accessibilityElement(children:.ignore).accessibilityLabel("StarMesh")
    }
}
private struct MeshPauseButton:View {
    var body:some View {
        Button(intent:MeshPauseIntent()) { Image(icon:"pause.fill").font(.body).foregroundStyle(.white).frame(width:44,height:44).background(.white.opacity(0.16),in:Circle()) }
            .buttonStyle(.plain).accessibilityLabel(say("Pause until Veloxity is open"))
    }
}
private struct MeshWords:View {
    let now:Now, stale:Bool
    var body:some View {
        VStack(alignment:.leading,spacing:2) {
            Text(now.title(stale)).font(.headline).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.75).contentTransition(.numericText())
            Text(now.detail(stale)).font(.subheadline).foregroundStyle(.white.opacity(0.72)).lineLimit(1).minimumScaleFactor(0.75).contentTransition(.numericText())
        }.accessibilityElement(children:.combine)
    }
}

struct MeshWidget:Widget {
    private let link = URL(string:"veloxity://starmesh")
    var body:some WidgetConfiguration {
        ActivityConfiguration(for:MeshActivityAttributes.self) { context in
            let runs = context.state.runs(context.isStale)
            VStack(spacing:0) {
                HStack(spacing:12) {
                    MeshWords(now:context.state,stale:context.isStale)
                    Spacer(minLength:0)
                    if runs { MeshPauseButton() }
                }.padding(.horizontal,18).padding(.top,14)
                MeshLand(near:runs ? context.state.near : 0,lit:runs).frame(height:78)
            }
            .activityBackgroundTint(Color(red:0.045,green:0.04,blue:0.04)).activitySystemActionForegroundColor(.white)
            .widgetURL(link)
        } dynamicIsland:{ context in
            let runs = context.state.runs(context.isStale)
            return DynamicIsland {
                // The side regions share their row with the TrueDepth camera.
                // Put all variable-length status text below that row.
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing:4) {
                        MeshSign(lit:runs).accessibilityHidden(true)
                        Text(verbatim:"StarMesh").font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
                    }.padding(.leading,4)
                }
                DynamicIslandExpandedRegion(.trailing) { if runs { MeshPauseButton().padding(.trailing,4) } }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing:2) {
                        Text(context.state.title(context.isStale)).font(.headline).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.78).contentTransition(.numericText())
                        if context.state.detail(context.isStale) != "StarMesh" {
                            Text(context.state.detail(context.isStale)).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8).contentTransition(.numericText())
                        }
                        MeshLand(near:runs ? context.state.near : 0,lit:runs).frame(height:52)
                    }.padding(.horizontal,8)
                }
            } compactLeading:{ MeshSign(lit:runs).accessibilityLabel("StarMesh")
            } compactTrailing:{
                if context.state.unread > 0 { Text(context.state.unread,format:.number).font(.caption.weight(.semibold)).foregroundStyle(ember).monospacedDigit() }
                else if runs { Text(context.state.near,format:.number).font(.caption.weight(.semibold)).monospacedDigit() }
            } minimal:{ MeshSign(lit:runs).accessibilityLabel(context.state.title(context.isStale)) }
            .widgetURL(link).keylineTint(ember)
        }
    }
}

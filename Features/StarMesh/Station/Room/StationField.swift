import SwiftUI

/// A station as its field: the lines along which a dipole sends (r = R·sin²θ), standing around the antenna. Devices are
/// lamps in it, as near as their signal is strong, and other stations stand outside. The lines are bright while there is a
/// connection. What runs along them are bytes that the station has counted, and when nothing is sent, nothing runs.
struct StationField:View {
    let live:StationLive?
    @State private var turn = Turn()
    @State private var sparks:[Spark] = []
    /// Without a line and without a push there is nothing to redraw.
    @State private var resting = false
    @GestureState private var held:CGFloat?
    @Environment(\.accessibilityReduceMotion) private var still
    private struct Turn { var from = 0.35, speed = 0.0, at = Date.distantPast
        func angle(_ now:Date) -> Double { from + speed / 1.7 * (1 - exp(-1.7 * max(0,min(20,now.timeIntervalSince(at))))) } }
    private struct Spark { let start:Date, way:Int, shell:Int, out:Bool, pace:Double }
    private var clients:[StationStatus.Client] { live?.status?.clients ?? [] }
    private var near:[StationStatus.Near] { live?.status?.near ?? [] }
    /// Near is loud: from -35 dBm at the antenna to -95 at the edge.
    private static func reach(_ rssi:Int) -> Double { rssi == 0 ? 0.55 : 0.28 + 0.62 * min(1,max(0,Double(-35 - rssi) / 60)) }

    var body:some View {
        TimelineView(.animation(minimumInterval:1 / 60,paused:(still || (live == nil && resting)) && held == nil)) { time in
            Canvas { pen,size in draw(pen,size,time.date) } symbols:{ ForEach(near) { one in Text(one.name).font(.face(size:13,weight:.medium)).foregroundStyle(Night.warm).shadow(color:.black,radius:3).tag(one.id) } }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance:10).updating($held) { move,held,_ in if abs(move.translation.width) > abs(move.translation.height) || held != nil { held = move.translation.width } }
            .onEnded { move in guard abs(move.translation.width) > abs(move.translation.height) else { return }; let now = Date(); turn = Turn(from:turn.angle(now) + move.translation.width / 150,speed:still ? 0 : max(-9,min(9,move.velocity.width / 150)),at:now) })
        .task(id:turn.at) { resting = false; try? await Task.sleep(for:.seconds(4)); if !Task.isCancelled { resting = true } }
        .onChange(of:live?.samples.last?.at) { _,_ in spark() }
        .accessibilityElement().accessibilityLabel(meshText("Field of the station")).accessibilityValue([meshText("%lld devices",clients.count),near.map(\.name).formatted()].filter { !$0.isEmpty }.joined(separator:", "))
    }
    /// One light for each doubling of the bytes. They leave over the time that the sample covers.
    private func spark() {
        guard !still, let last = live?.samples.last else { return }
        let now = Date(); sparks.removeAll { now.timeIntervalSince($0.start) > 6 }
        for (rate,out) in [(last.out,true),(last.into,false)] where rate > 0 {
            for n in 0..<min(26,Int(log2(rate / 8 + 1) * 1.7)) { sparks.append(.init(start:now + Double.random(in:0...2),way:Int.random(in:0..<Self.ways),shell:n % 3,out:out,pace:.random(in:1.5...2.4))) }
        }
    }
    private static let ways = 14, shells = [0.52,0.86,1.22]

    private func draw(_ pen:GraphicsContext,_ size:CGSize,_ now:Date) {
        let angle = turn.angle(now) + Double(held ?? 0) / 150, tilt = 0.36, scale = min(size.width / 2.5,size.height / 2.05), middle = CGPoint(x:size.width / 2,y:size.height * 0.50)
        let on = live != nil
        /// To the picture, and how far in front it is, from -1 to 1.
        func see(_ x:Double,_ y:Double,_ z:Double) -> (CGPoint,Double) {
            let a = x * cos(angle) + z * sin(angle), b = -x * sin(angle) + z * cos(angle), h = y * cos(tilt) - b * sin(tilt), d = y * sin(tilt) + b * cos(tilt), far = 3.4 / (3.4 - d)
            return (CGPoint(x:middle.x + a * scale * far,y:middle.y - h * scale * far),d)
        }
        func field(_ shell:Int,_ way:Int,_ part:Double) -> (CGPoint,Double) { let t = 0.10 + part * (.pi - 0.20), r = Self.shells[shell] * sin(t) * sin(t), p = Double(way) / Double(Self.ways) * 2 * .pi; return see(r * sin(t) * cos(p),r * cos(t) * 1.25,r * sin(t) * sin(p)) }
        var glow = pen; glow.blendMode = .plusLighter
        glow.fill(Path(ellipseIn:.init(x:middle.x - scale,y:middle.y - scale,width:scale * 2,height:scale * 2)),with:.radialGradient(Gradient(colors:[Night.ember.opacity(on ? 0.20 : 0.05),.clear]),center:middle,startRadius:0,endRadius:scale))
        // Each line is drawn in three parts, so that it can pass behind and come forward again.
        for shell in 0..<3 { for way in 0..<Self.ways { for part in 0..<3 {
            var path = Path(), deep = 0.0
            for n in 0...9 { let (p,d) = field(shell,way,(Double(part) + Double(n) / 9) / 3); deep += d; if n == 0 { path.move(to:p) } else { path.addLine(to:p) } }
            let front = min(1,max(0,(deep / 10 + 1.1) / 2.2)), light = (on ? 0.10 + 0.50 * front * front : 0.05 + 0.10 * front) * (1.15 - 0.28 * Double(shell))
            glow.stroke(path,with:.color((front > 0.6 ? Night.warm : Night.ember).opacity(light)),style:.init(lineWidth:0.6 + 0.9 * front,lineCap:.round))
        } } }
        // The antenna: two halves with the gap where it is fed.
        for end in [-1.0,1.0] { var rod = Path(); rod.move(to:see(0,0.035 * end,0).0); rod.addLine(to:see(0,0.30 * end,0).0); glow.stroke(rod,with:.color(Night.warm.opacity(on ? 1 : 0.4)),style:.init(lineWidth:3,lineCap:.round)) }
        var lamps:[(CGPoint,Double,CGFloat,Bool)] = []
        for one in clients { let p = Night.seed(one.id) * 2 * .pi, r = Self.reach(one.rssi), (at,d) = see(r * cos(p),0,r * sin(p)); lamps.append((at,d,0.62,true)) }
        for one in near {
            let p = Night.seed(one.id) * 2 * .pi, r = 1.18 + 0.12 * Self.reach(one.rssi), (at,d) = see(r * cos(p),0,r * sin(p)), lit = one.ago < 30
            var way = Path(); way.move(to:middle); way.addQuadCurve(to:at,control:see(r * 0.5 * cos(p),0.34,r * 0.5 * sin(p)).0); Night.thread(pen,way,lit:lit); lamps.append((at,d,0.95,lit))
            if let name = pen.resolveSymbol(id:one.id) { pen.draw(name,at:CGPoint(x:min(size.width - 40,max(40,at.x)),y:at.y + 24)) }
        }
        for (at,d,big,lit) in lamps.sorted(by:{ $0.1 < $1.1 }) { Night.lamp(pen,at,big * CGFloat(1 + 0.25 * d),strength:lit ? 1 : 0.4) }
        for one in sparks {
            let t = now.timeIntervalSince(one.start) / one.pace; guard t > 0, t < 1 else { continue }
            // From the feed over the crest and to the equator, or the other way.
            let ease = t * t * (3 - 2 * t), part = one.out ? ease * 0.5 : 0.5 - ease * 0.5, (at,d) = field(one.shell,one.way,one.way % 2 == 0 ? part : 1 - part), s = 1.5 + 0.9 * (d + 1), a = sin(t * .pi)
            glow.fill(Path(ellipseIn:.init(x:at.x - s * 3,y:at.y - s * 3,width:s * 6,height:s * 6)),with:.radialGradient(Gradient(colors:[Night.ember.opacity(0.7 * a),.clear]),center:at,startRadius:0,endRadius:s * 3)); glow.fill(Path(ellipseIn:.init(x:at.x - s / 2,y:at.y - s / 2,width:s,height:s)),with:.color(Night.warm.opacity(a)))
        }
    }
}

/// The last minutes of one measure, as a line. The newest value stands at its end.
struct StationTrace:View {
    let title:String, now:String, points:[Double]
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(alignment:.firstTextBaseline) { Text(title).font(.face(.body)).foregroundStyle(Night.warm); Spacer(); Text(now).font(.face(.body,.semibold)).monospacedDigit().foregroundStyle(Night.warm).contentTransition(.numericText()) }
            Canvas { pen,size in
                let shown = points.suffix(60), top = max(shown.max() ?? 1,0.000_1), low = shown.min().map { $0 < 0 ? $0 : 0 } ?? 0, tall = max(0.000_1,(low < 0 ? shown.max() ?? 0 : top) - low)
                guard shown.count > 1 else { return }
                func at(_ n:Int,_ v:Double) -> CGPoint { .init(x:size.width - CGFloat(shown.count - 1 - n) * size.width / 59,y:size.height - 3 - CGFloat((v - low) / tall) * (size.height - 8)) }
                var path = Path(); for (n,v) in shown.enumerated() { if n == 0 { path.move(to:at(n,v)) } else { path.addLine(to:at(n,v)) } }
                var under = path; under.addLine(to:.init(x:size.width,y:size.height)); under.addLine(to:.init(x:at(0,0).x,y:size.height)); under.closeSubpath()
                pen.fill(under,with:.linearGradient(Gradient(colors:[Night.ember.opacity(0.22),.clear]),startPoint:.zero,endPoint:.init(x:0,y:size.height))); pen.stroke(path,with:.color(Night.ember),style:.init(lineWidth:2,lineCap:.round,lineJoin:.round))
                let last = at(shown.count - 1,shown.last!); pen.fill(Path(ellipseIn:.init(x:last.x - 5,y:last.y - 3.5,width:7,height:7)),with:.color(Night.warm))
            }.frame(height:54).accessibilityHidden(true)
        }.padding(.horizontal,16).padding(.vertical,12).accessibilityElement(children:.combine)
    }
}

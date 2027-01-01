import SwiftUI

/// What the film shows. The words are invented, what happens to them is not: the shield that guards real conversations
/// found them, chose what stands there instead and brought them back.
struct ShieldScript:Sendable {
    var message:ShieldResult
    /// The answer as the service writes it, and as it is read here.
    var answer:ShieldResult
}

/// Where the film is. Everything on the stage follows from this one number, so it can be stopped, dragged and run back at any moment.
@MainActor @Observable final class ShieldReel {
    static let scenes = 6
    private static let lengths:[Double] = [2.6,2.6,3.0,2.6,4.2,2.8]
    private(set) var at = 0.0
    private(set) var plays = false
    @ObservationIgnored var still = false
    @ObservationIgnored var marks:[(at:Double,feel:TactileEvent)] = []
    @ObservationIgnored private var link:CADisplayLink?
    @ObservationIgnored private var last:CFTimeInterval = 0
    @ObservationIgnored private var dwell = 0.0
    var scene:Int { min(Self.scenes - 1,Int(at)) }
    var ended:Bool { at >= Double(Self.scenes) }
    func play() {
        if ended { at = 0 }
        plays = true; last = 0; dwell = 0
        if still { at = Double(scene) + 0.999 }
        guard link == nil else { return }
        let link = CADisplayLink(target:Pace { [weak self] in self?.step($0) },selector:#selector(Pace.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum:60,maximum:120,preferred:120); link.add(to:.main,forMode:.common); self.link = link
    }
    func pause() { plays = false; link?.invalidate(); link = nil }
    func seek(_ to:Double,quiet:Bool = false) {
        let new = min(Double(Self.scenes),max(0,to))
        if !quiet, let mark = marks.first(where:{ ($0.at > at && $0.at <= new) || ($0.at < at && $0.at >= new) }) { TouchFeedback.shared.play(mark.feel) }
        at = new
    }
    private func step(_ now:CFTimeInterval) {
        defer { last = now }
        guard plays, last > 0 else { return }
        let gone = min(0.05,now - last)
        // Without motion the six pictures follow one another, each at rest.
        if still { dwell += gone; if dwell > 3 { dwell = 0; if scene + 1 < Self.scenes { seek(Double(scene + 1) + 0.999) } else { at = Double(Self.scenes); pause() } }; return }
        seek(at + gone / Self.lengths[scene]); if ended { pause() }
    }
    private final class Pace:NSObject { let go:(CFTimeInterval)->Void; init(_ go:@escaping (CFTimeInterval)->Void) { self.go = go }; @objc func tick(_ link:CADisplayLink) { go(link.targetTimestamp) } }
}

private func ease(_ x:Double) -> Double { let q = min(1,max(0,x)); return q * q * (3 - 2 * q) }
/// How far something has come that begins and ends at these places of the film.
private func way(_ at:Double,_ from:Double,_ to:Double) -> Double { min(1,max(0,(at - from) / (to - from))) }
private func between(_ a:CGFloat,_ b:CGFloat,_ q:Double) -> CGFloat { a + (b - a) * q }

struct ShieldStage:View {
    let script:ShieldScript, at:Double
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var way_
    var body:some View {
        GeometryReader { box in picture(box.size).frame(width:box.size.width,height:box.size.height) }
            .environment(\.layoutDirection,.leftToRight)
            .accessibilityElement(children:.ignore).accessibilityLabel(ShieldWords.scene(min(5,Int(at)))).accessibilityValue(at < 2 ? script.message.original : at < 4 ? script.message.text : script.answer.original)
    }
    private func picture(_ size:CGSize) -> some View {
        let right = way_ == .rightToLeft, wide = min(size.width - 40,440), side = (size.width - wide) / 2
        let font = UIFont.face(ofSize:size.height < 420 ? 18 : 21), said = ShieldFlow(ShieldFlow.pieces(script.message.original,script.message.spans),font:font,width:wide,right:right)
        let told = ShieldFlow(ShieldFlow.pieces(script.answer.original,script.answer.spans),font:font,width:wide,right:right)
        let node = CGPoint(x:size.width / 2,y:44), top = max(20,min(size.height * 0.13,size.height * 0.62 - said.height))
        // The glass gets the room that is left: below the message while it is covered, between question and answer afterwards.
        let sentEnd = node.y + 34 + said.height * 0.62, answerEnd = max(sentEnd + 60,size.height - told.height - 18), full = max(20,min(64,(size.height - top - said.height - 24) / 2.5,(answerEnd - sentEnd - 16) / 2.5))
        let middle = CGPoint(x:size.width / 2,y:(sentEnd + answerEnd) / 2), home = CGPoint(x:size.width / 2,y:(top + said.height + size.height) / 2), icon = CGPoint(x:right ? side + 30 : size.width - side - 30,y:size.height - 34)
        // 04: the message leaves, the shield stays between it and what is true.
        let off = ease(way(at,3.05,3.85)), back = ease(way(at,4.0,4.95)), rest = ease(way(at,5.05,5.75))
        let small = 1 - 0.38 * off, sentY = between(top,node.y + 34,off) - 120 * rest
        let born = ease(way(at,2.0,2.35)), glass = CGPoint(x:between(middle.x,icon.x,rest),y:between(between(home.y,middle.y,off),icon.y,rest)), half = between(between(full * 0.6,full,born),11,rest)
        let filled = script.message.spans.isEmpty ? 0 : ease(way(at,2.4,3.0))
        let count = Double(max(1,script.message.spans.count)), sweepY = between(-60,said.height + top + 90,way(at,1.04,1.86))
        func seen(_ i:Int,_ y:CGFloat) -> Double { ease(Double((sweepY - (top + y)) / 34)) }
        func swap(_ i:Int) -> Double { ease(way(at,2.18 + 0.42 * Double(i) / count,2.52 + 0.42 * Double(i) / count)) }
        let spots = said.spots(swap), words = Double(max(1,spots.count))
        let fallen = between(sentEnd + 6,answerEnd,back), answerY = between(fallen,max(24,size.height * 0.24),rest)
        // A thing is itself again once its line has passed the glass.
        func home_(_ y:CGFloat) -> Double { 1 - ease(Double((fallen + y - middle.y + 26) / 40)) }
        var lineOf:[Int:CGFloat] = [:]; for one in told.spots({ _ in 1 }) { if let m = one.piece.mark { lineOf[m] = one.y } }
        let answer = told.spots { home_(lineOf[$0] ?? 0) }, spoken = Double(max(1,answer.count))
        return ZStack(alignment:.topLeading) {
            Rectangle().colorEffect(ShaderLibrary.shieldRoom(.float2(size),.color(SheetKit.paper),.color(SheetKit.tint),
                .float2(sweepY,sin(.pi * way(at,1.0,1.9)) > 0 ? 1 : 0),.float2(ease(way(at,3.3,3.8)) * (1 - ease(way(at,4.0,4.5))),(at < 4 ? -1 : 1) * way(at,at < 4 ? 3 : 4,at < 4 ? 4 : 5) * 130),.float2(middle.y - full * 1.2,sentEnd + 6),
                .float4(glass.x,glass.y,half,min(1,born * 1.5)),.float(filled),.float(scheme == .dark ? 1 : 0),.floatArray(lights(spots,side,top,glass,half,rest))))
            if at > 2.95, rest < 1 { service.position(x:node.x,y:between(-40,node.y,ease(way(at,2.95,3.25))) - 120 * rest) }
            ZStack(alignment:.topLeading) {
                ForEach(Array(spots.enumerated()),id:\.element.piece.id) { i,one in
                    let come = ease(way(at,0.05 + 0.72 * Double(i) / words,0.22 + 0.72 * Double(i) / words)), m = one.piece.mark, light = m.map { seen($0,one.y) } ?? 0
                    // A word that is recognised is drawn a hair towards the light, and lets go.
                    ShieldWordView(spot:one,font:font,high:said.high,here:come,seen:light,changed:m.map(swap) ?? 0).equatable()
                        .offset(x:one.x,y:one.y - 3 * sin(.pi * light))
                }
            }.frame(width:wide,height:said.height,alignment:.topLeading).scaleEffect(small,anchor:.top).offset(x:side,y:sentY).opacity(1 - 0.45 * back).opacity(rest > 0.98 ? 0 : 1)
            if at > 4 {
                ZStack(alignment:.topLeading) {
                    ForEach(Array(answer.enumerated()),id:\.element.piece.id) { i,one in
                        let come = ease(way(at,4.05 + 0.6 * Double(i) / spoken,4.16 + 0.6 * Double(i) / spoken)), q = one.piece.mark == nil ? 0 : home_(one.y)
                        ShieldWordView(spot:one,font:font,high:told.high,here:come,seen:one.piece.mark == nil ? 0 : come * (1 - rest),changed:q).equatable().offset(x:one.x,y:one.y)
                    }
                }.frame(width:wide,height:told.height,alignment:.topLeading).offset(x:side,y:answerY)
            }
            if rest > 0 { field(wide).position(x:size.width / 2,y:size.height - 34 + 90 * (1 - rest)) }
        }.frame(width:size.width,height:size.height).clipped()
    }
    private var service:some View {
        HStack(spacing:9) { Mark(name:"network",size:20); Text(ShieldWords.say("External AI")).font(.face(.subheadline,.medium)) }
            .foregroundStyle(SheetKit.ink).padding(.horizontal,16).frame(height:40).background(SheetKit.plate,in:Capsule())
    }
    /// The conversation's own field, where the shield comes to rest.
    private func field(_ wide:CGFloat) -> some View {
        HStack { Text(ShieldWords.say("Message")).font(.face(.body)).foregroundStyle(SheetKit.soft); Spacer() }
            .padding(.horizontal,20).frame(width:max(0,wide - 64),height:48).background(SheetKit.plate,in:Capsule()).offset(x:way_ == .rightToLeft ? 32 : -32)
    }
    /// Every true word leaves as one small light at the moment it is exchanged, and stays in the glass.
    private func lights(_ spots:[ShieldFlow.Spot],_ origin:CGFloat,_ top:CGFloat,_ glass:CGPoint,_ half:CGFloat,_ rest:Double) -> [Float] {
        var all:[Float] = []; let marked = spots.filter { $0.piece.mark != nil }
        guard !marked.isEmpty, at > 2.1 else { return [0,0,0,0] }
        for one in marked {
            let i = Double(one.piece.mark ?? 0), n = Double(marked.count)
            for k in 0..<3 {
                let q = way(at,2.24 + 0.42 * i / n + 0.03 * Double(k),2.62 + 0.42 * i / n + 0.05 * Double(k)); if q <= 0 { continue }
                let e = ease(q), a = i * 2.4 + Double(k) * 0.9 + at * 0.5
                let start = CGPoint(x:origin + one.x + one.wide * (0.25 + 0.25 * CGFloat(k)),y:top + one.y + 14), end = CGPoint(x:glass.x + half * 0.42 * cos(a),y:glass.y + half * 0.42 * sin(a * 1.3))
                // A bow, not a straight line: it falls first and is then drawn in.
                let bow = CGPoint(x:start.x + (end.x - start.x) * 0.15,y:(start.y + end.y) / 2 + 24)
                let x = (1 - e) * (1 - e) * start.x + 2 * e * (1 - e) * bow.x + e * e * end.x, y = (1 - e) * (1 - e) * start.y + 2 * e * (1 - e) * bow.y + e * e * end.y
                all += [Float(x),Float(y),Float(min(1,q * 8) * (0.85 - 0.45 * e) * (1 - 0.6 * rest)),Float(between(2.0,half * 0.05,e))]
            }
        }
        return all.isEmpty ? [0,0,0,0] : all
    }
}

/// The film with its words and the line it is moved along. Used when the shield is met for the first time, in the settings and in what is new.
struct ShieldFilm:View {
    let script:ShieldScript
    var starts = true
    @State private var reel = ShieldReel()
    @State private var held = false
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.scenePhase) private var phase
    var body:some View {
        VStack(spacing:0) {
            ShieldStage(script:script,at:reel.at).contentShape(Rectangle()).onTapGesture { toggle() }
            VStack(spacing:5) {
                Text(ShieldWords.scene(reel.scene)).font(.face(.title3,.medium)).contentTransition(.interpolate)
                Text(ShieldWords.scene(reel.scene,note:true)).font(.face(.callout)).foregroundStyle(SheetKit.soft).frame(minHeight:44,alignment:.top)
            }.multilineTextAlignment(.center).padding(.horizontal,24).padding(.top,14).animation(still ? nil : .snappy(duration:0.24),value:reel.scene)
            HStack(spacing:14) {
                Button(action:toggle) { Mark(name:reel.ended ? "arrow.counterclockwise" : reel.plays ? "pause.fill" : "play.fill",size:19).frame(width:44,height:44).contentShape(Circle()) }
                    .buttonStyle(.plain).accessibilityLabel(ShieldWords.say(reel.ended ? "Play again" : reel.plays ? "Pause" : "Play"))
                line
            }.padding(.horizontal,20).padding(.top,8)
        }
        .onAppear { reel.still = still; reel.marks = Self.feel(script); if starts { reel.play() } else { reel.seek(5.999,quiet:true) } }
        .onDisappear { reel.pause() }
        .onChange(of:phase) { _,now in if now != .active { reel.pause() } }
    }
    private func toggle() { TouchFeedback.shared.play(.detent); if reel.plays { reel.pause() } else { reel.play() } }
    /// Six stretches, one for each scene. A finger moves through them, forwards and back.
    private var line:some View {
        GeometryReader { box in
            HStack(spacing:4) {
                ForEach(0..<ShieldReel.scenes,id:\.self) { i in
                    GeometryReader { one in
                        Capsule().fill(SheetKit.ink.opacity(0.13)).overlay(alignment:.leading) { Capsule().fill(SheetKit.tint).frame(width:one.size.width * min(1,max(0,reel.at - Double(i)))) }.clipShape(Capsule())
                    }.frame(height:held ? 9 : 5)
                }
            }.frame(maxHeight:.infinity).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { touch in
                if !held { held = true; reel.pause() }
                let q = touch.location.x / max(1,box.size.width); reel.seek((mirrored ? 1 - q : q) * Double(ShieldReel.scenes))
            }.onEnded { _ in held = false })
            .animation(still ? nil : .spring(response:0.28,dampingFraction:0.8),value:held)
        }.frame(height:44)
        .accessibilityElement().accessibilityLabel(ShieldWords.say("Scene")).accessibilityValue(L10n.number(reel.scene + 1))
        .accessibilityAdjustableAction { reel.pause(); reel.seek(Double(reel.scene + ($0 == .increment ? 1 : -1)) + 0.999) }
    }
    @Environment(\.layoutDirection) private var direction
    private var mirrored:Bool { direction == .rightToLeft }
    /// A light tick for every word that is recognised, one for each that is exchanged, and one exact touch at the end.
    static func feel(_ script:ShieldScript) -> [(at:Double,feel:TactileEvent)] {
        let n = Double(max(1,script.message.spans.count))
        var all:[(at:Double,feel:TactileEvent)] = []
        for i in script.message.spans.indices {
            let q = Double(i) / n
            all.append((at:1.3 + 0.5 * q,feel:.traitTick)); all.append((at:2.4 + 0.42 * q,feel:.detent))
        }
        all.append((at:3.1,feel:.send)); all.append((at:5.72,feel:.traitSnap)); return all
    }
}

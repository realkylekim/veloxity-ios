import SwiftUI

/// Words that change on the spot.
struct ShieldMorph:View,Animatable {
    let result:ShieldResult, width:CGFloat, right:Bool
    var changed:Double
    var marks = true, steady = false
    var animatableData:Double { get { changed } set { changed = newValue } }
    private func share(_ i:Int) -> Double { min(1,max(0,changed * 1.4 - 0.4 * Double(i) / Double(max(1,result.spans.count)))) }
    var body:some View {
        let flow = ShieldFlow(ShieldFlow.pieces(result.original,result.spans),font:.face(ofSize:18),width:max(60,width),right:right)
        ZStack(alignment:.topLeading) {
            let spots = flow.spots(steady:steady,share)
            ForEach(spots,id:\.piece.id) { one in ShieldWordView(spot:one,font:flow.font,high:flow.high,here:1,seen:marks && one.piece.mark != nil ? 1 : 0,changed:one.piece.mark.map(share) ?? 0).equatable().offset(x:one.x,y:one.y) }
        }.frame(width:max(60,width),height:max(flow.high,flow.height),alignment:.topLeading).environment(\.layoutDirection,.leftToRight)
    }
}

/// Try it: your own words, what is found in them, and what somebody else would get. All of it happens in this page.
struct ShieldLab:View {
    @State private var text = ShieldWords.say("Hi, my name is Daniel Chen and I work at Halden Works. Please call me at +1 202-555-0112 or write to daniel@halden.example.")
    @State private var mode = 1
    @State private var step = 0
    @State private var cut = 0.5
    @State private var result:ShieldResult?
    @State private var studio = ShieldStudio(.automatic)
    @State private var back = ""
    @State private var covered = false
    @State private var running:Task<Void,Never>?
    @State private var detent = 0
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var still
    private let modes:[ShieldMode] = [.off,.automatic,.strict]
    private var right:Bool { direction == .rightToLeft }
    var body:some View {
        RoomPage(ShieldWords.say("Try it")) {
            Plate(title:ShieldWords.say("Your message"),note:ShieldWords.say("Everything on this page stays on this device. Nothing is sent and nothing is kept.")) { SheetEditor(hint:ShieldWords.say("Write something private"),text:$text,least:96,limit:1200) }
            TabsRow(titles:modes.map(\.title),index:$mode)
            if let result {
                found(result)
                compare(result)
                journey(result)
            }
        }
        .task(id:Key(text:text,mode:mode)) {
            if result != nil { try? await Task.sleep(for:.seconds(0.22)) }
            guard !Task.isCancelled else { return }
            let mode = modes[mode], text = text, company = ShieldWords.say("Halden Works")
            let made = await Task.detached { var one = ShieldStudio(mode,known:[ShieldKnown(text:company,kind:.organization)]); let r = one.session.preview(text); return (one,r) }.value
            guard !Task.isCancelled else { return }
            studio = made.0; running?.cancel(); back = ""; step = 0; covered = false
            withAnimation(still ? nil : .snappy(duration:0.3)) { result = made.1 }
        }
    }
    private struct Key:Equatable { var text:String, mode:Int }
    private func found(_ result:ShieldResult) -> some View {
        let counts = Dictionary(grouping:result.spans,by:\.kind).mapValues(\.count), kinds = counts.keys.sorted { $0.rawValue < $1.rawValue }
        return Plate(title:result.spans.isEmpty ? nil : ShieldWords.say("Found")) {
            if kinds.isEmpty { PlateRow(icon:"checkmark",title:ShieldWords.say("Nothing private found")) }
            ForEach(kinds,id:\.self) { kind in if kind != kinds.first { PlateLine(inset:54) }; PlateRow(icon:kind.icon,title:kind.title) { Text(L10n.number(counts[kind] ?? 0)).font(.face(.body)).monospacedDigit().foregroundStyle(SheetKit.soft) } }
        }
    }
    /// The same place in both versions. The line between them follows the finger.
    private func compare(_ result:ShieldResult) -> some View {
        VStack(alignment:.leading,spacing:8) {
            HStack { Text(ShieldWords.say("What you wrote")); Spacer(); Text(ShieldWords.say("What they get")) }.font(.face(.subheadline)).foregroundStyle(SheetKit.soft).padding(.horizontal,16)
            GeometryReader { box in
                let inner = box.size.width - 36, x = box.size.width * (right ? 1 - cut : cut)
                ZStack(alignment:.topLeading) {
                    ShieldMorph(result:result,width:inner,right:right,changed:0,steady:true).padding(18).mask(alignment:.leading) { Rectangle().frame(width:right ? nil : x).padding(.leading,right ? x : 0) }
                    ShieldMorph(result:result,width:inner,right:right,changed:1,steady:true).padding(18).mask(alignment:.leading) { Rectangle().frame(width:right ? x : nil).padding(.leading,right ? 0 : x) }
                    Capsule().fill(SheetKit.tint).frame(width:3,height:box.size.height - 20).offset(x:x - 1.5,y:10)
                    Capsule().fill(.clear).frame(width:26,height:44).modifier(GlassShape(shape:Capsule())).offset(x:x - 13,y:box.size.height - 52)
                }.environment(\.layoutDirection,.leftToRight).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:4).onChanged { touch in
                    let q = min(1,max(0,touch.location.x / box.size.width)); cut = right ? 1 - q : q
                    let at = Int(cut * 10); if at != detent { detent = at; TouchFeedback.shared.play(at == 0 || at == 10 ? .detent : .traitTick) }
                })
            }.frame(height:high(result) + 74).background(SheetKit.plate,in:.rect(cornerRadius:SheetKit.corner,style:.continuous))
            .onGeometryChange(for:CGFloat.self,of:{ $0.size.width }) { width = $0 }
            .accessibilityElement().accessibilityLabel(ShieldWords.say("What they get")).accessibilityValue(cut > 0.5 ? result.original : result.text)
            .accessibilityAdjustableAction { cut = min(1,max(0,cut + ($0 == .increment ? 0.25 : -0.25))) }
        }
    }
    @State private var width:CGFloat = 340
    private func high(_ result:ShieldResult) -> CGFloat { ShieldFlow(ShieldFlow.pieces(result.original,result.spans),font:.face(ofSize:18),width:max(60,width - 36),right:right).height }
    /// Three steps, each done by the engine when it is asked for.
    private func journey(_ result:ShieldResult) -> some View {
        VStack(alignment:.leading,spacing:14) {
            Text(ShieldWords.say("Step by step")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).padding(.leading,16)
            Group {
                switch step {
                case 0,1: ShieldMorph(result:result,width:width - 36,right:right,changed:covered ? 1 : 0)
                case 2: Text(verbatim:body(result)).font(.system(.footnote,design:.monospaced)).textSelection(.enabled).environment(\.layoutDirection,.leftToRight)
                default: Text(back).font(.face(size:18)).lineSpacing(5)
                }
            }.frame(maxWidth:.infinity,minHeight:96,alignment:.topLeading).padding(18).background(SheetKit.plate,in:.rect(cornerRadius:SheetKit.corner,style:.continuous))
            RoomButton(title:ShieldWords.say(["Exchange","Look at what goes out","Bring the answer back","Start over"][min(3,step)])) { next(result) }
        }
    }
    private func body(_ result:ShieldResult) -> String {
        let value = AIJSON.object(["role":"user","content":.text(result.text)])
        return (value.any as? [String:Any]).flatMap { try? JSONSerialization.data(withJSONObject:$0,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]) }.map { String(decoding:$0,as:UTF8.self) } ?? result.text
    }
    private func next(_ result:ShieldResult) {
        running?.cancel()
        switch step {
        case 0: step = 1; withAnimation(still ? nil : .easeInOut(duration:0.95)) { covered = true }; TouchFeedback.shared.play(.confirm)
        case 1: withAnimation(still ? nil : .snappy(duration:0.26)) { step = 2 }; TouchFeedback.shared.play(.send)
        case 2:
            back = ""; withAnimation(still ? nil : .snappy(duration:0.26)) { step = 3 }
            // An answer that names everything it was given, cut into pieces that do not care where a word ends.
            let names = result.spans.map(\.instead), sent = names.isEmpty ? result.text : ShieldWords.say("Got it. I noted %@.",ShieldWords.list(names))
            var parts:[String] = []; studio.bring(sent) { parts.append($0) }
            running = Task { for part in parts { try? await Task.sleep(for:.milliseconds(36)); if Task.isCancelled { return }; back += part }; TouchFeedback.shared.play(.traitSnap) }
        default: withAnimation(still ? nil : .snappy(duration:0.26)) { step = 0; covered = false; back = "" }; TouchFeedback.shared.play(.retract)
        }
    }
}

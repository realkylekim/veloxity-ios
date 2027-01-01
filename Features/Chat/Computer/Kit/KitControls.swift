import SwiftUI
import UIKit

/// A switch whose drop stretches while it is held, and can be pulled over.
struct KitToggle:View {
    let on:Bool, set:(Bool)->Void
    @State private var held = false
    @State private var pull:CGFloat?
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.layoutDirection) private var way
    var body:some View {
        let wide:CGFloat = held && !still ? 31 : 25, room:CGFloat = 52 - 6 - wide, at = pull ?? (on ? room : 0)
        Capsule().fill(SheetKit.ink.opacity(0.18)).overlay { Capsule().fill(SheetKit.tint).opacity(min(1,max(0,at / max(1,room)))) }
            .frame(width:52,height:31)
            .overlay(alignment:.leading) { Capsule().fill(.white).shadow(color:.black.opacity(0.18),radius:2,y:1).frame(width:wide,height:25).padding(.horizontal,3).offset(x:at) }
            .animation(still ? .easeOut(duration:0.12) : Kit.spring,value:on).animation(Kit.quick,value:held)
            .frame(minWidth:52,minHeight:44).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { drag in
                held = true
                let by = drag.translation.width * (way == .rightToLeft ? -1 : 1); if abs(by) > 4 { pull = min(room,max(0,(on ? room : 0) + by)) }
            }.onEnded { _ in
                let next = pull.map { $0 > room / 2 } ?? !on
                withAnimation(Kit.spring) { held = false; pull = nil }
                if next != on { TouchFeedback.shared.play(.detent); set(next) }
            })
    }
}

/// A tick that is written, and a line for what is only partly chosen.
struct KitCheck:View {
    enum Value { case off, on, some }
    let value:Value
    var size:CGFloat = 24
    @Environment(\.accessibilityReduceMotion) private var still
    private struct Tick:Shape { func path(in r:CGRect) -> Path { var p = Path(); p.move(to:CGPoint(x:r.width * 0.27,y:r.height * 0.52)); p.addLine(to:CGPoint(x:r.width * 0.44,y:r.height * 0.69)); p.addLine(to:CGPoint(x:r.width * 0.75,y:r.height * 0.33)); return p } }
    private struct Dash:Shape { func path(in r:CGRect) -> Path { var p = Path(); p.move(to:CGPoint(x:r.width * 0.3,y:r.midY)); p.addLine(to:CGPoint(x:r.width * 0.7,y:r.midY)); return p } }
    var body:some View {
        let line = StrokeStyle(lineWidth:size * 0.11,lineCap:.round,lineJoin:.round)
        ZStack {
            RoundedRectangle(cornerRadius:size * 0.32,style:.continuous).strokeBorder(SheetKit.ink.opacity(0.34),lineWidth:1.6).opacity(value == .off ? 1 : 0)
            RoundedRectangle(cornerRadius:size * 0.32,style:.continuous).fill(SheetKit.tint).scaleEffect(value == .off ? 0.5 : 1).opacity(value == .off ? 0 : 1)
            Tick().trim(from:0,to:value == .on ? 1 : 0).stroke(SheetKit.onTint,style:line).environment(\.layoutDirection,.leftToRight)
            Dash().trim(from:0,to:value == .some ? 1 : 0).stroke(SheetKit.onTint,style:line)
        }.frame(width:size,height:size).animation(still ? nil : .spring(response:0.28,dampingFraction:0.78),value:value).accessibilityHidden(true)
    }
}
struct KitRadio:View {
    let on:Bool
    var body:some View {
        ZStack { Circle().strokeBorder(on ? SheetKit.tint : SheetKit.ink.opacity(0.34),lineWidth:on ? 7 : 1.6); Circle().fill(SheetKit.tint).opacity(on ? 0.0001 : 0) }
            .frame(width:24,height:24).animation(Kit.spring,value:on).accessibilityHidden(true)
    }
}

/// A slider that grows under the finger and says its value above it. Further away from the track the same way of the finger
/// moves it less, so every value can be reached.
struct KitSlider:View {
    let value:Double, range:ClosedRange<Double>, step:Double?, digits:Int, name:String, set:(Double)->Void
    @State private var now:Double?
    @State private var last:CGFloat = 0
    @Environment(\.layoutDirection) private var way
    @Environment(\.accessibilityReduceMotion) private var still
    private func text(_ value:Double) -> String { value.formatted(.number.precision(.fractionLength(0...digits))) }
    private func fit(_ next:Double) -> Double { let next = min(range.upperBound,max(range.lowerBound,next)); guard let step, step > 0 else { return next }; return min(range.upperBound,range.lowerBound + ((next - range.lowerBound) / step).rounded() * step) }
    var body:some View {
        GeometryReader { box in
            let long = max(1,range.upperBound - range.lowerBound), shown = now ?? value, share = min(1,max(0,(shown - range.lowerBound) / long)), high:CGFloat = now == nil ? 6 : 14, x = 11 + (box.size.width - 22) * share
            ZStack(alignment:.leading) {
                Capsule().fill(SheetKit.ink.opacity(0.13)).frame(height:high)
                Capsule().fill(SheetKit.tint).frame(width:max(high,x),height:high)
                Circle().fill(.white).shadow(color:.black.opacity(0.22),radius:3,y:1).frame(width:22,height:22).scaleEffect(now == nil || still ? 1 : 1.18).offset(x:x - 11)
                if now != nil { Text(text(shown)).font(.face(.footnote)).monospacedDigit().foregroundStyle(SheetKit.ink).padding(.horizontal,10).padding(.vertical,6).background(SheetKit.plate,in:Capsule()).shadow(color:.black.opacity(0.18),radius:8,y:3).fixedSize().frame(width:80).offset(x:x - 40,y:-36).transition(.scale(scale:0.7,anchor:.bottom).combined(with:.opacity)) }
            }.frame(maxHeight:.infinity).contentShape(Rectangle()).animation(Kit.quick,value:now == nil)
            .gesture(DragGesture(minimumDistance:0).onChanged { drag in
                let sign:CGFloat = way == .rightToLeft ? -1 : 1, wide = max(1,box.size.width - 22)
                if now == nil {
                    last = drag.location.x; let at = sign < 0 ? box.size.width - drag.location.x : drag.location.x
                    now = abs(at - x) < 26 ? value : range.lowerBound + long * Double(min(1,max(0,(at - 11) / wide)))
                    TouchFeedback.shared.play(.traitTick); return
                }
                let fine = 1 / (1 + max(0,abs(drag.translation.height) - 44) / 50), old = fit(now!)
                now = min(range.upperBound,max(range.lowerBound,now! + Double((drag.location.x - last) * sign / wide * fine) * long)); last = drag.location.x
                let next = fit(now!); if next != old { set(next); if step != nil || next == range.lowerBound || next == range.upperBound { TouchFeedback.shared.play(.traitTick) } }
            }.onEnded { _ in if let now { set(fit(now)) }; now = nil })
        }.frame(height:44)
        .accessibilityElement().accessibilityLabel(name).accessibilityValue(text(value)).accessibilityAdjustableAction { by in set(fit(value + (by == .increment ? 1 : -1) * (step ?? (range.upperBound - range.lowerBound) / 20))) }
    }
}

/// Less, the number, more. Held, it goes on faster and faster. The number itself can be written.
struct KitStepper:View {
    let value:Double, range:ClosedRange<Double>, step:Double, digits:Int, name:String, set:(Double)->Void
    @State private var words:String?
    @State private var going:Task<Void,Never>?
    @State private var side = 0
    @State private var now = 0.0
    @FocusState private var writes:Bool
    private var text:String { value.formatted(.number.precision(.fractionLength(digits)).grouping(.never)) }
    private func go(_ sign:Int) {
        side = sign; now = value
        func one() -> Bool { let next = min(range.upperBound,max(range.lowerBound,now + Double(sign) * step)); guard next != now else { TouchFeedback.shared.play(.effortLimit); return false }; now = next; TouchFeedback.shared.play(.traitTick); set(next); return true }
        guard one() else { return }
        going = Task { try? await Task.sleep(for:.milliseconds(380)); var wait = 130.0; while !Task.isCancelled { guard one() else { return }; try? await Task.sleep(for:.milliseconds(Int(wait))); wait = max(28,wait * 0.9) } }
    }
    private func half(_ icon:String,_ sign:Int) -> some View {
        let end = sign < 0 ? value <= range.lowerBound : value >= range.upperBound
        return Mark(name:icon,size:16).foregroundStyle(SheetKit.ink.opacity(end ? 0.3 : 1)).frame(width:44,height:38).background { Capsule().fill(Kit.press).opacity(side == sign ? 1 : 0).padding(3) }.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { _ in if side == 0 { go(sign) } }.onEnded { _ in going?.cancel(); going = nil; side = 0 }).animation(Kit.quick,value:side)
    }
    var body:some View {
        HStack(spacing:0) {
            half("minus",-1)
            TextField("",text:Binding(get:{ words ?? text },set:{ words = $0 })).font(.face(.body)).monospacedDigit().multilineTextAlignment(.center).keyboardType(digits > 0 ? .decimalPad : .numbersAndPunctuation).focused($writes).frame(width:max(44,CGFloat(max(text.count,3)) * 11)).submitLabel(.done)
                .onChange(of:writes) { _,on in if on { words = text } else { if let next = words.flatMap({ Double($0.replacingOccurrences(of:",",with:".")) }) { set(min(range.upperBound,max(range.lowerBound,next))) }; words = nil } }.onSubmit { writes = false }
            half("plus",1)
        }.background(Kit.fill,in:Capsule()).overlay { Capsule().strokeBorder(SheetKit.tint,lineWidth:writes ? 2 : 0) }
        .accessibilityElement().accessibilityLabel(name).accessibilityValue(text).accessibilityAdjustableAction { by in set(min(range.upperBound,max(range.lowerBound,value + (by == .increment ? step : -step)))) }
    }
}

/// How far something is, or that it goes on without saying how far.
struct KitProgress:View {
    let share:Double?
    @Environment(\.accessibilityReduceMotion) private var still
    var body:some View {
        GeometryReader { box in
            ZStack(alignment:.leading) {
                Capsule().fill(SheetKit.ink.opacity(0.13))
                if let share { Capsule().fill(SheetKit.tint).frame(width:max(8,box.size.width * min(1,max(0,share)))).animation(.smooth(duration:0.35),value:share) }
                else {
                    // One drop that runs, long in the middle and short at the ends.
                    TimelineView(.animation(minimumInterval:still ? 0.5 : nil)) { time in
                        let t = time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy:1.5) / 1.5, wide = box.size.width * (0.16 + 0.26 * sin(.pi * t)), x = (box.size.width - wide) * (0.5 - 0.5 * cos(.pi * t))
                        Capsule().fill(SheetKit.tint).frame(width:wide).offset(x:still ? (box.size.width - wide) / 2 : x)
                    }
                }
            }
        }.frame(height:8).clipShape(Capsule()).accessibilityElement().accessibilityValue(share.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "")
    }
}

/// What is chosen, and a menu of everything it could be.
struct KitDropdown:View {
    let options:[String], chosen:Int?, shown:String, name:String, pick:(Int)->Void
    @State private var anchor = KitAnchor()
    var body:some View {
        Button {
            anchor.menu { KitPage(groups:[options.enumerated().map { at,one in KitItem(title:one,mark:at == chosen ? .chosen : .none) { pick(at) } }]) }
        } label:{ HStack(spacing:8) { Text(shown).font(.face(.body)).lineLimit(1).contentTransition(.opacity); Mark(name:"chevron.up.chevron.down",size:13).foregroundStyle(SheetKit.soft) }.padding(.horizontal,14).frame(minHeight:38).background(KitAnchorView(anchor:anchor)) }
            .buttonStyle(KitPressing(look:.soft)).disabled(options.isEmpty).accessibilityLabel(name).accessibilityValue(shown)
    }
}

/// The parts of something, side by side. The drop runs to what is chosen, and can be pulled there. Papers can be closed and put
/// in another order when the program allows it.
struct KitTabs:View {
    let titles:[String], chosen:Int, pick:(Int)->Void
    var close:((Int)->Void)? = nil
    var full = false
    /// How narrow one of them may get before the row starts to scroll.
    var least:CGFloat = 90
    @Namespace private var drop
    @State private var over:Int?
    @State private var frames:[Int:CGRect] = [:]
    @Environment(\.accessibilityReduceMotion) private var still
    var body:some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing:2) {
                    ForEach(Array(titles.enumerated()),id:\.offset) { at,title in
                        let on = at == (over ?? chosen)
                        HStack(spacing:4) {
                            Text(title).font(.face(.subheadline)).lineLimit(1).truncationMode(.middle).frame(maxWidth:220)
                            if on, let close, titles.count > 1 { Button { TouchFeedback.shared.play(.retract); close(at) } label:{ Mark(name:"window.close",size:12).frame(width:26,height:32).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(L10n.string("Close tab",table:.computer)) }
                        }
                        .padding(.leading,least < 90 ? 8 : 16).padding(.trailing,on && close != nil && titles.count > 1 ? 6 : least < 90 ? 8 : 16).frame(minWidth:full ? least : nil,maxWidth:full ? .infinity : nil,minHeight:36).foregroundStyle(on ? SheetKit.ink : SheetKit.soft)
                        .background { if on { Capsule().fill(SheetKit.plate).overlay(Capsule().fill(SheetKit.ink.opacity(0.1))).shadow(color:.black.opacity(0.1),radius:3,y:1).matchedGeometryEffect(id:"drop",in:drop) } }
                        .contentShape(Capsule()).onTapGesture { if at != chosen { TouchFeedback.shared.play(.tab); pick(at) } }
                        .background { GeometryReader { box in Color.clear.preference(key:Frames.self,value:[at:box.frame(in:.named("tabs"))]) } }
                        .accessibilityElement(children:.combine).accessibilityAddTraits(on ? [.isButton,.isSelected] : .isButton).accessibilityAction { pick(at) }.id(at)
                    }
                }.padding(3).background(Kit.fill,in:Capsule()).coordinateSpace(name:"tabs").onPreferenceChange(Frames.self) { frames = $0 }
                .animation(still ? .easeOut(duration:0.12) : Kit.spring,value:over ?? chosen)
                .simultaneousGesture(LongPressGesture(minimumDuration:0.16).sequenced(before:DragGesture(minimumDistance:0,coordinateSpace:.named("tabs"))).onChanged { value in
                    guard case .second(true,let drag?) = value, let next = frames.first(where:{ $0.value.minX <= drag.location.x && $0.value.maxX > drag.location.x })?.key, next != over else { return }
                    over = next; TouchFeedback.shared.play(.traitTick)
                }.onEnded { _ in if let over, over != chosen { pick(over) }; over = nil })
            }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize,axes:.horizontal).clipShape(Capsule()).onChange(of:chosen) { _,next in withAnimation(Kit.spring) { reader.scrollTo(next) } }
        }.frame(height:44).onChange(of:titles) { _,_ in over = nil }
    }
    private struct Frames:PreferenceKey { static let defaultValue:[Int:CGRect] = [:]; static func reduce(value:inout [Int:CGRect],nextValue:()->[Int:CGRect]) { value.merge(nextValue()) { $1 } } }
}

/// The line between two areas. It is thin until somebody takes it, stops at good places, and closes the smaller side when it is
/// pushed all the way.
struct KitDivider:View {
    let value:CGFloat, range:ClosedRange<CGFloat>, stops:[CGFloat], set:(CGFloat)->Void, fold:()->Void
    @State private var from:CGFloat?
    @State private var over = false
    @Environment(\.layoutDirection) private var way
    var body:some View {
        ZStack { SheetKit.line.frame(width:1).opacity(from == nil ? 0.8 : 0); Capsule().fill(from == nil ? SheetKit.ink.opacity(over ? 0.3 : 0) : SheetKit.tint).frame(width:4,height:44) }
            .frame(width:1).frame(maxHeight:.infinity).overlay { Color.clear.frame(width:24).contentShape(Rectangle()).onHover { over = $0 }.gesture(DragGesture(minimumDistance:2,coordinateSpace:.global).onChanged { drag in
                if from == nil { from = value; TouchFeedback.shared.play(.traitTick) }
                let want = from! + drag.translation.width * (way == .rightToLeft ? -1 : 1), next = min(range.upperBound,max(range.lowerBound,want)), near = stops.first { abs($0 - next) < 8 }
                if let near, near != value { TouchFeedback.shared.play(.detent) }; set(near ?? next)
            }.onEnded { drag in let want = from! + drag.translation.width * (way == .rightToLeft ? -1 : 1); from = nil; if want < range.lowerBound - 60 { TouchFeedback.shared.play(.retract); fold() } }) }
            .animation(Kit.quick,value:over).zIndex(2).accessibilityElement().accessibilityAdjustableAction { by in set(min(range.upperBound,max(range.lowerBound,value + (by == .increment ? 24 : -24)))) }.accessibilityLabel(ComputerAgent.say("Width of the sidebar"))
    }
}

/// What goes on below a row of controls gets softer towards the edge instead of being cut by it.
struct KitFade:View {
    let high:CGFloat
    var body:some View { SoftBlur(edge:.bottom).frame(height:high).allowsHitTesting(false).accessibilityHidden(true) }
}

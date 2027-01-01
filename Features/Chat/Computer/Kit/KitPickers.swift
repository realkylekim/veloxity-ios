import SwiftUI
import UIKit

/// A month as a sheet of days. The name of the month leads to all months, so a birthday is not two hundred taps away.
struct KitDate:View {
    let date:Date, name:String, set:(Date)->Void
    @State private var anchor = KitAnchor()
    var body:some View {
        Button { anchor.pop(width:316) { close in KitMonth(date:date) { set($0); close() } } } label:{ HStack(spacing:8) { Mark(name:"calendar",size:17).foregroundStyle(SheetKit.soft); Text(date.formatted(date:.abbreviated,time:.omitted)).font(.face(.body)).monospacedDigit() }.padding(.horizontal,14).frame(minHeight:38).background(KitAnchorView(anchor:anchor)) }
            .buttonStyle(KitPressing(look:.soft)).accessibilityLabel(name).accessibilityValue(date.formatted(date:.long,time:.omitted))
    }
}
struct KitMonth:View {
    let date:Date, set:(Date)->Void
    @State private var month:Date
    @State private var year = false
    private let calendar = Calendar.current
    init(date:Date,set:@escaping (Date)->Void) { self.date = date; self.set = set; _month = State(initialValue:Calendar.current.dateInterval(of:.month,for:date)?.start ?? date) }
    private var days:[Date?] {
        let count = calendar.range(of:.day,in:.month,for:month)?.count ?? 30, lead = (calendar.component(.weekday,from:month) - calendar.firstWeekday + 7) % 7
        return Array(repeating:nil,count:lead) + (0..<count).map { calendar.date(byAdding:.day,value:$0,to:month) }
    }
    private func move(_ by:Int) { TouchFeedback.shared.play(.traitTick); withAnimation(Kit.quick) { month = calendar.date(byAdding:year ? .year : .month,value:by,to:month) ?? month } }
    var body:some View {
        VStack(spacing:8) {
            HStack(spacing:0) {
                Button { move(-1) } label:{ Mark(name:"chevron.backward",size:16).frame(width:44,height:44) }.buttonStyle(KitPressing()).accessibilityLabel(L10n.string("Back",table:.computer))
                Button { withAnimation(Kit.spring) { year.toggle() } } label:{ Text(month.formatted(year ? .dateTime.year() : .dateTime.year().month(.wide))).font(.face(.headline)).frame(maxWidth:.infinity,minHeight:44) }.buttonStyle(KitPressing())
                Button { move(1) } label:{ Mark(name:"chevron.forward",size:16).frame(width:44,height:44) }.buttonStyle(KitPressing()).accessibilityLabel(L10n.string("Forward",table:.computer))
            }
            if year {
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:6),count:3),spacing:6) {
                    ForEach(0..<12,id:\.self) { at in
                        let one = calendar.date(bySetting:.month,value:at + 1,of:calendar.dateInterval(of:.year,for:month)!.start)!
                        Button { withAnimation(Kit.spring) { month = calendar.dateInterval(of:.month,for:one)!.start; year = false } } label:{ Text(one.formatted(.dateTime.month(.abbreviated))).font(.face(.body)).frame(maxWidth:.infinity,minHeight:50) }.buttonStyle(KitPressing(look:calendar.isDate(one,equalTo:date,toGranularity:.month) ? .main : .soft))
                    }
                }
            } else {
                let names = calendar.veryShortStandaloneWeekdaySymbols
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:0),count:7),spacing:2) {
                    ForEach(0..<7,id:\.self) { at in Text(names[(at + calendar.firstWeekday - 1) % 7]).font(.face(.caption)).foregroundStyle(SheetKit.soft).frame(height:24) }
                    ForEach(Array(days.enumerated()),id:\.offset) { _,day in
                        if let day {
                            let on = calendar.isDate(day,inSameDayAs:date), today = calendar.isDateInToday(day)
                            Button { TouchFeedback.shared.play(.traitSnap); set(day) } label:{ Text("\(calendar.component(.day,from:day))").font(.face(today && !on ? .headline : .body)).monospacedDigit().foregroundStyle(on ? SheetKit.onTint : today ? SheetKit.tint : SheetKit.ink).frame(width:40,height:40).background { if on { Circle().fill(SheetKit.tint) } } }
                                .buttonStyle(KitPressing()).accessibilityLabel(day.formatted(date:.complete,time:.omitted)).accessibilityAddTraits(on ? .isSelected : [])
                        } else { Color.clear.frame(height:40) }
                    }
                }
            }
        }.padding(12).foregroundStyle(SheetKit.ink)
    }
}

/// A color, by where it lies, by its number, or one that was used before.
struct KitColor:View {
    let color:UIColor, name:String, set:(UIColor)->Void
    @State private var anchor = KitAnchor()
    var body:some View {
        Button { anchor.pop(width:300) { _ in KitPalette(color:color,set:set) } } label:{ Circle().fill(Color(uiColor:color)).overlay(Circle().strokeBorder(SheetKit.ink.opacity(0.2),lineWidth:1)).frame(width:32,height:32).frame(width:44,height:44).background(KitAnchorView(anchor:anchor)) }
            .buttonStyle(KitPressing()).accessibilityLabel(name).accessibilityValue(KitPalette.hex(color))
    }
}
struct KitPalette:View {
    let set:(UIColor)->Void
    @State private var hue:CGFloat = 0
    @State private var full:CGFloat = 0
    @State private var light:CGFloat = 0
    @State private var alpha:CGFloat = 1
    @State private var words = ""
    @AppStorage("computer.kit.colors") private var used = ""
    @FocusState private var writes:Bool
    init(color:UIColor,set:@escaping (UIColor)->Void) {
        self.set = set
        var h:CGFloat = 0, s:CGFloat = 0, b:CGFloat = 0, a:CGFloat = 1; color.getHue(&h,saturation:&s,brightness:&b,alpha:&a)
        _hue = State(initialValue:h); _full = State(initialValue:s); _light = State(initialValue:b); _alpha = State(initialValue:a); _words = State(initialValue:Self.hex(color))
    }
    static func hex(_ color:UIColor) -> String { var r:CGFloat = 0, g:CGFloat = 0, b:CGFloat = 0, a:CGFloat = 0; color.getRed(&r,green:&g,blue:&b,alpha:&a); return "#" + [r,g,b].map { String(format:"%02X",Int((min(1,max(0,$0)) * 255).rounded())) }.joined() }
    private var now:UIColor { UIColor(hue:hue,saturation:full,brightness:light,alpha:alpha) }
    private func tell(_ done:Bool = false) { words = Self.hex(now); set(now); if done { used = ([words] + used.split(separator:",").map(String.init).filter { $0 != words }).prefix(8).joined(separator:",") } }
    private func take(_ text:String) {
        let text = text.trimmingCharacters(in:CharacterSet(charactersIn:"# ")); guard text.count == 6, let n = UInt32(text,radix:16) else { return }
        var h:CGFloat = 0, s:CGFloat = 0, b:CGFloat = 0, a:CGFloat = 1; UIColor(red:CGFloat(n >> 16 & 255) / 255,green:CGFloat(n >> 8 & 255) / 255,blue:CGFloat(n & 255) / 255,alpha:1).getHue(&h,saturation:&s,brightness:&b,alpha:&a)
        hue = h; full = s; light = b; tell(true)
    }
    var body:some View {
        VStack(spacing:14) {
            GeometryReader { box in
                ZStack { Color(hue:hue,saturation:1,brightness:1); LinearGradient(colors:[.white,.white.opacity(0)],startPoint:.leading,endPoint:.trailing); LinearGradient(colors:[.black.opacity(0),.black],startPoint:.top,endPoint:.bottom) }
                    .clipShape(RoundedRectangle(cornerRadius:16,style:.continuous))
                    .overlay { drop.position(x:full * box.size.width,y:(1 - light) * box.size.height) }.environment(\.layoutDirection,.leftToRight).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0).onChanged { full = min(1,max(0,$0.location.x / box.size.width)); light = 1 - min(1,max(0,$0.location.y / box.size.height)); tell() }.onEnded { _ in tell(true) })
            }.frame(height:170)
            GeometryReader { box in
                LinearGradient(colors:stride(from:0.0,through:1,by:1 / 6).map { Color(hue:$0,saturation:1,brightness:1) },startPoint:.leading,endPoint:.trailing).clipShape(Capsule()).padding(.vertical,8)
                    .overlay { drop.position(x:12 + hue * (box.size.width - 24),y:18) }.environment(\.layoutDirection,.leftToRight).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0).onChanged { hue = min(1,max(0,($0.location.x - 12) / (box.size.width - 24))); tell() }.onEnded { _ in tell(true) })
            }.frame(height:36)
            HStack(spacing:12) {
                RoundedRectangle(cornerRadius:12,style:.continuous).fill(Color(uiColor:now)).frame(width:46,height:42)
                TextField("",text:$words).font(.face(.body)).monospacedDigit().textInputAutocapitalization(.characters).autocorrectionDisabled().focused($writes).padding(.horizontal,14).frame(height:42).modifier(KitWell(focus:writes)).onSubmit { take(words) }.accessibilityLabel(ComputerAgent.say("Number of the color"))
            }
            if !used.isEmpty { HStack(spacing:0) { ForEach(used.split(separator:",").map(String.init),id:\.self) { one in Button { take(one) } label:{ Circle().fill(Color(uiColor:NativeControl.color(one))).overlay(Circle().strokeBorder(SheetKit.ink.opacity(0.2),lineWidth:1)).frame(width:26,height:26).frame(maxWidth:.infinity,minHeight:40) }.buttonStyle(KitPressing()).accessibilityLabel(one) } } }
        }.padding(16).foregroundStyle(SheetKit.ink)
    }
    private var drop:some View { Circle().fill(Color(uiColor:now)).overlay(Circle().strokeBorder(.white,lineWidth:3)).shadow(color:.black.opacity(0.35),radius:3).frame(width:26,height:26) }
}

/// Where one is. Every part leads there, and what has no room waits behind the first drop.
struct KitCrumbs:View {
    struct Part:Identifiable { let id:Int, title:String, icon:String?, go:()->Void }
    let parts:[Part]
    @State private var anchor = KitAnchor()
    var body:some View {
        ViewThatFits(in:.horizontal) { ForEach(Array(stride(from:parts.count,through:1,by:-1)),id:\.self) { row($0) } }.accessibilityElement(children:.contain)
    }
    private func row(_ shown:Int) -> some View {
        HStack(spacing:0) {
            if shown < parts.count {
                Button { anchor.menu { KitPage(groups:[parts.dropLast(shown).reversed().map { part in KitItem(title:part.title,icon:part.icon ?? "folder",act:part.go) }]) } } label:{ Mark(name:"ellipsis",size:18).frame(width:36,height:36).background(KitAnchorView(anchor:anchor)) }.buttonStyle(KitPressing()).accessibilityLabel(ComputerAgent.say("Folder above"))
                Mark(name:"chevron.forward",size:10).foregroundStyle(SheetKit.soft)
            }
            ForEach(parts.suffix(shown)) { part in
                let last = part.id == parts.last?.id
                Button { TouchFeedback.shared.play(.traitTick); part.go() } label:{ HStack(spacing:6) { if let icon = part.icon { Mark(name:icon,size:17) }; Text(part.title).font(.face(last ? .headline : .subheadline)).lineLimit(1) }.padding(.horizontal,9).frame(minHeight:36).foregroundStyle(last ? SheetKit.ink : SheetKit.soft) }.buttonStyle(KitPressing()).accessibilityAddTraits(last ? .isHeader : [])
                if !last { Mark(name:"chevron.forward",size:10).foregroundStyle(SheetKit.soft.opacity(0.7)) }
            }
        }.fixedSize(horizontal:shown > 1,vertical:false)
    }
}

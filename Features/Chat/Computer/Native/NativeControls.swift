import SwiftUI
import UIKit

/// The registry: which control of this device stands for which control of a program. Each one shows what the program says,
/// and tells it at once what a hand did.
struct NativeControl:View {
    let state:NativeState, id:String
    var label:String? = nil
    /// Below each other when there is little room or the letters are large.
    var stacked = false
    @ObservedObject private var box:NativeBox
    init(_ state:NativeState,_ id:String,label:String? = nil,stacked:Bool = false) { self.state = state; self.id = id; self.label = label; self.stacked = stacked; box = state.box(id) }

    private var program:NativeProgram { state.program }
    private var value:DotValue { program.value(id) }
    private func name(_ node:PartNode) -> String { label ?? [node.name,node.text,node.tip,node.hint].first { !$0.isEmpty } ?? "" }
    private func set(_ next:DotValue) { program.set(id,next) }

    var body:some View {
        if let node = state[id], !node.hidden {
            control(node).disabled(node.off).opacity(node.off ? 0.45 : 1)
                // What a mouse sees when it rests on something, a finger sees when it stays.
                .modifier(KitTip(text:node.kind.isList || node.kind == .text || node.kind == .button || node.kind == .toggle || node.tip == name(node) ? "" : node.tip))
        }
    }
    @ViewBuilder private func control(_ node:PartNode) -> some View {
        switch node.kind {
        case .switch,.toggle: HStack(spacing:12) { words(name(node)).frame(maxWidth:.infinity,alignment:.leading); KitToggle(on:value.isOn) { set(.flag($0)) } }.frame(minHeight:30).padding(.vertical,-7).modifier(Spoken(name:name(node),on:value.isOn,toggle:true) { set(.flag(!value.isOn)) })
        // A check mark that says neither yes nor no has no value at all.
        case .check: Button { TouchFeedback.shared.play(.detent); set(.flag(!value.isOn)) } label:{ HStack(spacing:12) { KitCheck(value:value == .none ? .some : value.isOn ? .on : .off); words(name(node)).frame(maxWidth:.infinity,alignment:.leading) }.frame(minHeight:30).contentShape(Rectangle()) }.buttonStyle(.plain).modifier(Spoken(name:name(node),on:value.isOn,toggle:true) { set(.flag(!value.isOn)) })
        case .radio: Button { TouchFeedback.shared.play(.detent); set(.flag(true)) } label:{ HStack(spacing:12) { KitRadio(on:value.isOn); words(name(node)).frame(maxWidth:.infinity,alignment:.leading) }.frame(minHeight:30).contentShape(Rectangle()) }.buttonStyle(.plain).modifier(Spoken(name:name(node),on:value.isOn,toggle:false) { set(.flag(true)) })
        case .slider: slider(node)
        case .spin: spin(node)
        case .combo: combo(node)
        case .entry,.search: field(node)
        case .date: row(node) { KitDate(date:Self.day.date(from:value.string) ?? .now,name:name(node)) { set(.text(Self.day.string(from:$0))) } }
        case .color: row(node) { KitColor(color:Self.color(value.string),name:name(node)) { set(.text(Self.hex($0))) } }
        case .font: row(node) { NativeFont(name:value.string) { set(.text($0)) } }
        case .file: NativeFileRow(state:state,id:id,title:name(node),path:value.string)
        case .progress: VStack(alignment:.leading,spacing:8) { if !name(node).isEmpty { words(name(node)) }; KitProgress(share:share(node)).accessibilityLabel(name(node)) }.frame(minHeight:30)
        case .busy: VStack(alignment:.leading,spacing:8) { if !name(node).isEmpty { words(name(node)) }; KitProgress(share:nil).accessibilityLabel(name(node)) }.frame(minHeight:30)
        case .button,.link: Button { TouchFeedback.shared.play(.confirm); program.press(id) } label:{ HStack(spacing:12) { if let command = CommandSense.read(node) { Mark(name:command.glyph) }; Text(name(node)).font(.face(.body)).frame(maxWidth:.infinity,alignment:.leading) }.frame(minHeight:30).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(node.danger ? Color.red : SheetKit.tint)
        case .expander: Button { set(.flag(!value.isOn)) } label:{ HStack { words(name(node)); Spacer(minLength:12); Mark(name:"chevron.down",size:16).rotationEffect(.degrees(value.isOn ? 0 : -90)).foregroundStyle(SheetKit.soft) }.frame(minHeight:30).contentShape(Rectangle()) }.buttonStyle(.plain)
        case .label: Text(node.text.isEmpty ? node.name : node.text).font(.face(node.bold ? .headline : .body)).foregroundStyle(node.bold ? SheetKit.ink : SheetKit.soft).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
        case .image: NativePicture(state:state,name:node.icon,size:56).frame(maxWidth:.infinity)
        case .status: Text(node.text).font(.face(.footnote)).foregroundStyle(SheetKit.soft)
        case .text: NativeWriter(state:state,id:id)
        case .list,.table,.tree,.icons: NativeList(state:state,id:id)
        default: EmptyView()
        }
    }
    private func words(_ text:String) -> some View { Text(text).font(.face(.body)).foregroundStyle(SheetKit.ink) }
    @ViewBuilder private func row<V:View>(_ node:PartNode,@ViewBuilder _ content:()->V) -> some View {
        let name = name(node)
        if stacked, !name.isEmpty { VStack(alignment:.leading,spacing:6) { words(name); content() }.frame(maxWidth:.infinity,alignment:.leading) }
        else { HStack(spacing:12) { if !name.isEmpty { words(name); Spacer(minLength:8) }; content() } }
    }
    private func field(_ node:PartNode) -> some View {
        Group {
            if let label, !stacked { HStack(spacing:16) { words(label).fixedSize(); NativeEntry(state:state,id:id) } }
            else { VStack(alignment:.leading,spacing:0) { if let label { Text(label).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }; NativeEntry(state:state,id:id) } }
        }.padding(.vertical,-7).accessibilityElement(children:.contain).accessibilityLabel(name(node))
    }
    private func share(_ node:PartNode) -> Double { let low = node.least ?? 0, high = node.most ?? 1; return high > low ? min(1,max(0,(value.double - low) / (high - low))) : 0 }
    private func slider(_ node:PartNode) -> some View {
        let low = node.least ?? 0, high = max(low + 0.0001,node.most ?? 1), step = node.step.map { min($0,high - low) }
        return VStack(alignment:.leading,spacing:4) {
            HStack { words(name(node)); Spacer(); Text(value.double.formatted(.number.precision(.fractionLength(0...max(0,node.digits ?? 1))))).font(.face(.subheadline)).monospacedDigit().foregroundStyle(SheetKit.soft) }
            KitSlider(value:min(high,max(low,value.double)),range:low...high,step:step,digits:max(0,node.digits ?? 1),name:name(node)) { set(.number($0)) }
        }
    }
    private func spin(_ node:PartNode) -> some View {
        let low = node.least ?? 0, high = max(low,node.most ?? 100), step = node.step ?? 1
        return row(node) { KitStepper(value:value.double,range:low...high,step:step,digits:node.digits ?? 0,name:name(node)) { set(.number($0)) } }
    }
    private func combo(_ node:PartNode) -> some View {
        let now = node.n.flatMap { node.opts.indices.contains($0) ? node.opts[$0] : nil } ?? (node.text.isEmpty ? node.name : node.text)
        return row(node) {
            KitDropdown(options:node.opts,chosen:node.n,shown:now,name:name(node)) { program.pick(id,$0) }
        }
    }
    private static let day:DateFormatter = { let one = DateFormatter(); one.locale = Locale(identifier:"en_US_POSIX"); one.calendar = Calendar(identifier:.gregorian); one.dateFormat = "yyyy-MM-dd"; return one }()
    static func color(_ text:String) -> UIColor {
        let hex = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard let all = UInt32(hex.count == 6 ? hex + "ff" : hex,radix:16) else { return .gray }
        return UIColor(red:CGFloat(all >> 24 & 255) / 255,green:CGFloat(all >> 16 & 255) / 255,blue:CGFloat(all >> 8 & 255) / 255,alpha:CGFloat(all & 255) / 255)
    }
    static func hex(_ color:UIColor) -> String {
        var r:CGFloat = 0, g:CGFloat = 0, b:CGFloat = 0, a:CGFloat = 0; color.getRed(&r,green:&g,blue:&b,alpha:&a)
        return "#" + [r,g,b,a].map { String(format:"%02x",Int((min(1,max(0,$0)) * 255).rounded())) }.joined()
    }

    /// One thing for whoever cannot see it, however many drawings it is made of.
    private struct Spoken:ViewModifier {
        let name:String, on:Bool, toggle:Bool, act:()->Void
        func body(content:Content) -> some View {
            content.accessibilityElement(children:.ignore).accessibilityLabel(name).accessibilityValue(toggle ? ComputerAgent.say(on ? "On" : "Off") : "").accessibilityAddTraits(on && !toggle ? [.isButton,.isSelected] : .isButton).accessibilityAction { act() }
        }
    }
}

/// A picture a program names.
struct NativePicture:View {
    let state:NativeState, name:String
    var size:CGFloat = 24
    @State private var turn = 0
    var body:some View {
        Group {
            if size <= 30, let drawn = NativeIcons.drawn(name) { Mark(name:drawn,size:size) }
            else if let image = NativeIcons.shared.image(name,state.link) { Image(uiImage:image).resizable().scaledToFit().frame(width:size,height:size) }
            else if let drawn = NativeIcons.drawn(name) { Mark(name:drawn,size:size * 0.7).foregroundStyle(SheetKit.soft) }
        }
        .id(turn).accessibilityHidden(true)
        .onReceive(NotificationCenter.default.publisher(for:NativeIcons.ready)) { if $0.object as? String == name { turn += 1 } }
    }
}

/// The letters of a program: the families it can have are those of the computer, so only the size is changed here.
private struct NativeFont:View {
    let name:String, set:(String)->Void
    var body:some View {
        let parts = name.split(separator:" "), size = parts.last.flatMap { Int($0) } ?? 11, family = parts.last.flatMap { Int($0) } == nil ? name : parts.dropLast().joined(separator:" ")
        HStack(spacing:10) { Text(family).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).lineLimit(1); KitStepper(value:Double(size),range:6...72,step:1,digits:0,name:family) { set("\(family) \(Int($0))") } }
    }
}


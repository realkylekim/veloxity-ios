import SwiftUI

/// Behind the small shield beside the message field: what was covered in this conversation, and exactly what went out.
struct ShieldInspector:View {
    let conversation:UUID, fleeting:Bool, close:()->Void, settings:()->Void
    @State private var open = false
    private var store:ShieldStore { .shared }
    var body:some View {
        let all = store.receipts[conversation] ?? [], last = all.last
        SheetPage(title:ShieldRoom.heading,close:close) {
            if let last {
                let kinds = last.counts.keys.sorted { $0.rawValue < $1.rawValue }, sum = last.counts.values.reduce(0,+), provider = ProviderStore.shared.state.provider(last.provider)
                VStack(spacing:6) {
                    Mark(name:"checkmark.shield",size:38).foregroundStyle(SheetKit.tint)
                    Text(sum == 0 ? ShieldWords.say("Nothing private found") : ShieldWords.say("%@ details covered",L10n.number(sum))).font(.face(.title3,.medium)).monospacedDigit()
                    if let provider { Text(ShieldWords.say("before your last message went to %@",provider.name)).font(.face(.callout)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.center) }
                }.frame(maxWidth:.infinity).padding(.top,4)
                if !kinds.isEmpty {
                    Plate(note:last.changedMedia + last.heldMedia > 0 ? ShieldWords.say("Pictures and files: %1$@ changed, %2$@ held back.",L10n.number(last.changedMedia),L10n.number(last.heldMedia)) : nil) {
                        ForEach(kinds,id:\.self) { kind in if kind != kinds.first { PlateLine(inset:54) }; PlateRow(icon:kind.icon,title:kind.title) { Text(L10n.number(last.counts[kind] ?? 0)).font(.face(.body)).monospacedDigit().foregroundStyle(SheetKit.soft) } }
                    }
                }
                Plate(title:ShieldWords.say("What went out"),note:ShieldWords.say("Your own details are not shown here. Names in this text are made up.")) {
                    Text(last.sent.trimmingCharacters(in:.whitespacesAndNewlines)).font(.face(.callout)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(16)
                    if !last.instruction.isEmpty {
                        PlateLine()
                        PlateRow(title:ShieldWords.say("Rules and background"),action:{ withAnimation(.snappy(duration:0.26)) { open.toggle() } }) { Mark(name:open ? "chevron.up" : "chevron.down",size:14).foregroundStyle(SheetKit.soft) }
                        if open { Text(last.instruction).font(.face(.footnote)).foregroundStyle(SheetKit.soft).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,16).padding(.bottom,16) }
                    }
                }
            } else { Text(ShieldWords.say("Nothing was sent from this conversation yet.")).font(.face(.callout)).foregroundStyle(SheetKit.soft).frame(maxWidth:.infinity).padding(.vertical,24) }
            Plate {
                PlateRow(title:ShieldWords.say("In this conversation")) {
                    ShieldModeChoice(title:ShieldWords.say("In this conversation"),mode:Binding(get:{ store.settings.conversations[conversation] },set:{ new in store.change { $0.conversations[conversation] = new } }))
                }; PlateLine()
                RoomRow("gearshape",ShieldRoom.heading,action:settings)
            }
            Text(ShieldWords.say("Covered is not the same as anonymous. What a message is about can still point to you.")).font(.face(.footnote)).foregroundStyle(SheetKit.soft).padding(.horizontal,16)
        }
    }
    static func show(_ host:UIViewController,conversation:UUID,fleeting:Bool) {
        weak var page:UIViewController?
        let one = SheetKit.host(ShieldInspector(conversation:conversation,fleeting:fleeting,close:{ page?.dismiss(animated:true) },settings:{ page?.dismiss(animated:true) { ShieldRoom.show(host) } }),tall:false); page = one
        host.present(one,animated:true)
    }
}

/// Asked when words cannot be exchanged without spoiling the result, or something cannot be made safe.
struct ShieldQuestionSheet:View {
    let question:ShieldQuestion, answer:(Bool)->Void
    @State private var shown = false
    var body:some View {
        SheetPage(title:ShieldWords.say("Send your real details?"),close:{ answer(false) }) {
            VStack(spacing:12) { BrandMark(question.provider,size:46); Text(reason).font(.face(.body)).multilineTextAlignment(.center) }.frame(maxWidth:.infinity).padding(.top,6).padding(.horizontal,8)
            if !question.counts.isEmpty {
                Plate {
                    let kinds = question.counts.keys.sorted { $0.rawValue < $1.rawValue }
                    ForEach(kinds,id:\.self) { kind in if kind != kinds.first { PlateLine(inset:54) }; PlateRow(icon:kind.icon,title:kind.title) { Text(L10n.number(question.counts[kind] ?? 0)).font(.face(.body)).foregroundStyle(SheetKit.soft) } }
                    if !question.items.isEmpty {
                        PlateLine(); PlateRow(title:ShieldWords.say(shown ? "Hide them" : "Show them"),action:{ withAnimation(.snappy(duration:0.26)) { shown.toggle() } })
                        if shown { Text(question.items.joined(separator:"\n")).font(.face(.callout)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,16).padding(.bottom,16) }
                    }
                }
            }
            VStack(spacing:10) { RoomButton(title:ShieldWords.say("Don’t send them")) { answer(false) }; RoomButton(title:ShieldWords.say(question.reason == .spoken ? "Allow in this conversation" : "Send this once"),quiet:true) { answer(true) } }
        }
    }
    private var reason:String {
        let name = question.provider.name
        return switch question.reason {
        case .spoken: ShieldWords.say("%@ will read this aloud. Stand-ins can’t be turned back in a recording.",name)
        case .picture: ShieldWords.say("This picture can’t be made safe with certainty. %@ would see it as it is.",name)
        case .video: ShieldWords.say("Private things in a video can’t be covered yet. %@ would get all of it.",name)
        case .audio: ShieldWords.say("This recording can’t be written down on this device. %@ would hear all of it.",name)
        case .document: ShieldWords.say("This file can’t be read on this device. %@ would get all of it.",name)
        case .amounts: ShieldWords.say("The answer depends on exact figures. %@ would get them as they are.",name)
        case .dates: ShieldWords.say("The answer depends on exact dates. %@ would get them as they are.",name)
        case .place: ShieldWords.say("The answer depends on the exact place. %@ would get it as it is.",name)
        case .outward: ShieldWords.say("“%@” wants to use details that were covered. It works outside this device.",question.tool ?? name)
        }
    }
}

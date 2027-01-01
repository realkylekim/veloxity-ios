import SwiftUI

private func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.computer) : L10n.filled(key,table:.computer,values) }

/// Everything that was done, newest first.
struct ComputerDeeds:View {
    @State private var deeds:[ComputerDeed]?
    @State private var whole = false
    @State private var names = [PersonalSettings.main:BrowserAgent.say("Your main Dot"),PersonalSettings.companion:words("Companions")]
    var body:some View {
        VStack(alignment:.leading,spacing:22) {
            if let deeds {
                if deeds.isEmpty { Text(say("Everything Dots do on your computers is listed here.")).font(.face(.body)).foregroundStyle(SheetKit.soft).padding(.horizontal,18) }
                else {
                    Slab(note:say("Kept on this device only.")) {
                        // Not a lazy stack: the settings list measures this page, and a lazy one only guesses its height.
                        VStack(spacing:0) {
                            ForEach(whole ? deeds : Array(deeds.prefix(40))) { deed in
                                if deed.id != deeds.first?.id { PlateLine(inset:18) }
                                VStack(alignment:.leading,spacing:3) {
                                    Text(deed.detail.isEmpty ? deed.tool.replacingOccurrences(of:"_",with:" ") : deed.detail).font(.system(.subheadline,design:.monospaced)).lineLimit(4)
                                    Text([deed.leave == .refused ? say("You said no") : deed.worked ? deed.leave == .asked ? say("You allowed it") : "" : say("Did not work"),deed.name,names[deed.agent] ?? "",L10n.date(deed.at)].filter { !$0.isEmpty }.joined(separator:", ")).font(.face(.footnote)).foregroundStyle(deed.worked ? SheetKit.soft : Color.red).fixedSize(horizontal:false,vertical:true)
                                }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,18).padding(.vertical,11).accessibilityElement(children:.combine)
                            }
                        }
                    }
                    if !whole, deeds.count > 40 { Slab { PlateRow(title:L10n.string("Show all",table:.common),action:{ whole = true }) } }
                    Slab { PlateRow(icon:"trash",title:say("Clear the list"),destructive:true,action:{ Task { await ComputerAudit.shared.erase(); self.deeds = [] } }) }
                }
            } else { ProgressView().frame(maxWidth:.infinity).padding(40) }
        }
        .task { deeds = await ComputerAudit.shared.all(); for dot in await ComputerDots.dots() { names[dot.id] = dot.name } }
    }
}

/// Where one Dot has other computers, or other rules, than the rest.
struct ComputerDots:View {
    @ObservedObject private var book = ComputerBook.shared
    @State private var first = ComputerSettings.load().first
    @State private var dots:[(id:String,name:String)] = [(PersonalSettings.main,BrowserAgent.say("Your main Dot")),(PersonalSettings.companion,words("Companions"))]
    static func dots() async -> [(id:String,name:String)] {
        guard !HybridRuntime.requiresDevice, let value = try? await ChatAPI().json("dots"), let list = value["dots"] as? [Object] else { return [] }
        return list.compactMap { dot in (dot["id"] as? String).map { ($0,dot["name"] as? String ?? $0) } }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:26) {
            ForEach(dots,id:\.id) { dot in
                VStack(alignment:.leading,spacing:8) {
                    Text(dot.name).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).padding(.leading,18).accessibilityAddTraits(.isHeader)
                    Slab {
                        PlateRow(title:say("Starts with")) {
                            Choice(say("Starts with"),selection:Binding(get:{ first[dot.id] },set:{ now in first[dot.id] = now; ComputerSettings.edit { $0.first[dot.id] = now } })) {
                                Text(say("What fits best")).tag(UUID?.none)
                                ForEach(book.all) { Text($0.name).tag(UUID?.some($0.id)) }
                            }
                        }
                        ForEach(book.all) { computer in
                            PlateLine(inset:18)
                            PlateRow(title:computer.name) {
                                Choice(computer.name,selection:Binding(get:{ computer.dots[dot.id] },set:{ now in book.edit(computer.id) { $0.dots[dot.id] = now } })) {
                                    Text(say("As set there")).tag(ComputerMode?.none)
                                    ForEach(ComputerMode.allCases.filter { $0 != .sandbox || computer.kind == .linux },id:\.self) { Text(ComputerText.mode($0)).tag(ComputerMode?.some($0)) }
                                }
                            }
                        }
                    }
                }
            }
        }
        .task { dots += await Self.dots() }
    }
}

struct ComputerLimits:View {
    @State private var set = ComputerSettings.load()
    var body:some View {
        VStack(alignment:.leading,spacing:22) {
            Slab(note:say("When a limit is reached, the Dot says what is done and what is left.")) {
                line(say("Steps for one answer"),L10n.number(set.steps),Binding(get:{ Double(set.steps) },set:{ set.steps = Int($0) }),10...200,10)
                PlateLine(inset:18)
                line(say("Time for one command"),Duration.seconds(set.seconds).formatted(.units(allowed:[.minutes,.seconds],width:.abbreviated)),Binding(get:{ Double(set.seconds) },set:{ set.seconds = Int($0) }),30...1800,30)
                PlateLine(inset:18)
                line(say("Close when unused for"),Duration.seconds(set.rest * 60).formatted(.units(allowed:[.minutes],width:.abbreviated)),Binding(get:{ Double(set.rest) },set:{ set.rest = Int($0) }),1...60,1)
            }
            if !set.readers.isEmpty {
                Slab(note:say("These services may read what your computers show, because an answer is written there.")) {
                    ForEach(set.readers.sorted(),id:\.self) { name in
                        if name != set.readers.min() { PlateLine(inset:18) }
                        PlateRow(title:name) { Button { set.readers.remove(name) } label:{ Mark(name:"xmark",size:15).foregroundStyle(SheetKit.soft).frame(width:44,height:44) }.buttonStyle(.borderless).accessibilityLabel(BrowserAgent.say("Remove %@",name)) }
                    }
                }
            }
        }
        .onChange(of:set) { _,now in ComputerSettings.edit { $0.steps = now.steps; $0.seconds = now.seconds; $0.rest = now.rest; $0.readers = now.readers } }
    }
    private func line(_ title:String,_ value:String,_ at:Binding<Double>,_ range:ClosedRange<Double>,_ step:Double) -> some View {
        VStack(alignment:.leading,spacing:6) {
            HStack { Text(title).font(.face(.body)); Spacer(); Text(value).font(.face(.body)).monospacedDigit().foregroundStyle(SheetKit.soft) }
            Slider(value:at,in:range,step:step).accessibilityLabel(title).accessibilityValue(value)
        }.padding(18)
    }
}

/// The licences ask for their own words, so these stay as they were written.
struct ComputerLicenses:View {
    @State private var parts = (Bundle.main.url(forResource:"Computer-LICENSES",withExtension:"txt").flatMap { try? String(contentsOf:$0,encoding:.utf8) } ?? "").components(separatedBy:"\n\n")
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text(say("Computer uses the work of iSH, FreeRDP, OpenSSL, russh, Alpine Linux and the programs in Dot OS. Their terms:")).font(.face(.body))
            VStack(alignment:.leading,spacing:0) { ForEach(parts.indices,id:\.self) { Text(parts[$0] + "\n").font(.system(.caption,design:.monospaced)).fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading) } }.environment(\.layoutDirection,.leftToRight)
        }
        .padding(.horizontal,2)
    }
}

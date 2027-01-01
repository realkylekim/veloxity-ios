import SwiftUI

/// The planet with everything that is near, and the ways to the rest.
struct MeshHome:View {
    @State private var hub = StarMesh.shared.hub
    @State private var chosen:MeshAddress?
    @Environment(\.meshWay) private var way
    var body:some View {
        ZStack(alignment:.bottom) {
            MeshSkyView(chosen:$chosen,level:chosen == nil ? 0.48 : 0.38,middle:way.seat.place.middle).ignoresSafeArea()
            VStack(spacing:12) {
                if let node = chosen.flatMap({ hub.map.nodes[$0] }) { MeshNodeCard(hub:hub,node:node) { withAnimation(.snappy(duration:0.3)) { chosen = nil } }.transition(.move(edge:.bottom).combined(with:.opacity)) }
                else if !hub.running { start.transition(.opacity) }
                else if hub.settings.on, !hub.settings.keep, !hub.settings.asked { offer.transition(.opacity) }
                if hub.settings.on { transfers; dock }
            }.frame(maxWidth:560).padding(.horizontal,way.seat.place.beside ? 16 : way.seat.place.side).padding(.bottom,way.seat.place.beside ? max(20,-way.seat.place.foot) : -way.seat.place.foot).offset(y:way.seat.landed ? 0 : 420)
                .animation(.spring(response:0.85,dampingFraction:0.82),value:way.seat.landed)
        }
        .overlay(alignment:.top) { MeshBar(title:"StarMesh",detail:state).opacity(way.seat.landed ? 1 : 0).animation(.easeOut(duration:0.7),value:way.seat.landed) }
        .modifier(MeshCorner(button:RoundGlass("gearshape",label:meshText("StarMesh settings")) { way.go(.rules) }))
        .animation(.snappy(duration:0.3),value:hub.running)
        .onChange(of:hub.map.nodes[chosen ?? ""] == nil) { _,gone in if gone { chosen = nil } }
    }
    private var state:String {
        guard hub.running else { return meshText("Off") }
        if !hub.ports.isEmpty, hub.ports.values.allSatisfy({ $0 == .denied || $0 == .missing || $0 == .off }) { return meshText("Allow Local Network and Bluetooth in the Settings app") }
        let there = hub.map.nodes.values.count { $0.steps != nil }
        if there == 0 { return meshText("Looking for devices nearby") }
        if let rest = hub.resting { return meshText(rest == .heat ? "Cooling down, not passing anything on" : "Saving battery, not passing anything on") }
        return there == 1 ? meshText("1 device") : meshText("%lld devices",there)
    }
    private var start:some View {
        VStack(alignment:.leading,spacing:14) {
            Text(meshText("A network of the devices around you")).font(.face(.title3,.semibold))
            Text(meshText("Talk, pass models and libraries on, and lend each other a model. There is no internet, account or server in between. It works while Veloxity is open.")).font(.face(.subheadline)).foregroundStyle(.white.opacity(0.72)).fixedSize(horizontal:false,vertical:true)
            Button { TouchFeedback.shared.play(.confirm); hub.settings.on = true } label:{ Text(meshText("Turn on")).font(.face(.body,.semibold)).foregroundStyle(SheetKit.onTint).frame(maxWidth:.infinity,minHeight:50).background(SheetKit.tint,in:Capsule()) }.buttonStyle(.plain)
            Button { way.go(.stations) } label: {
                Label(meshText("Stations"),icon:"antenna").font(.face(.body,.medium)).frame(maxWidth:.infinity,minHeight:44)
            }.buttonStyle(.plain)
        }.padding(22).modifier(GlassShape(shape:RoundedRectangle(cornerRadius:30,style:.continuous)))
    }
    /// Asked once. The answer can be changed in the settings.
    private var offer:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(meshText("Keep going in the background?")).font(.face(.headline))
            Text(meshText("Messages then also arrive when Veloxity is not open. iOS asks for your location for this; where you are is not looked at, stored or sent.")).font(.face(.subheadline)).foregroundStyle(.white.opacity(0.72)).fixedSize(horizontal:false,vertical:true)
            HStack(spacing:10) {
                Button { withAnimation(.snappy(duration:0.3)) { hub.settings.asked = true } } label:{ Text(meshText("Not now")).font(.face(.body,.medium)).frame(maxWidth:.infinity,minHeight:48).background(.white.opacity(0.12),in:Capsule()) }
                Button { TouchFeedback.shared.play(.confirm); withAnimation(.snappy(duration:0.3)) { StarMesh.shared.keeper.turn(true) } } label:{ Text(meshText("Keep going")).font(.face(.body,.semibold)).foregroundStyle(SheetKit.onTint).frame(maxWidth:.infinity,minHeight:48).background(SheetKit.tint,in:Capsule()) }
            }.buttonStyle(.plain)
        }.padding(20).modifier(GlassShape(shape:RoundedRectangle(cornerRadius:30,style:.continuous)))
    }
    @ViewBuilder private var transfers:some View {
        let live = hub.getting.filter { $0.state != .done }
        if !live.isEmpty {
            Button { way.go(.shelf) } label:{
                VStack(spacing:9) {
                    let done = live.reduce(Int64(0)) { $0 + $1.done }, all = max(1,live.reduce(Int64(0)) { $0 + $1.parcel.bytes }), rate = live.reduce(0.0) { $0 + $1.rate }
                    HStack { Text(live.count == 1 ? live[0].parcel.title : meshText("%lld transfers",live.count)).font(.face(.subheadline,.medium)).lineLimit(1); Spacer(minLength:12); Text(rate > 0 ? meshText("%@ per second",MeshNames.size(Int64(rate))) : MeshState.text(live[0])).font(.face(.footnote)).foregroundStyle(.white.opacity(0.66)).monospacedDigit() }
                    MeshMeter(part:Double(done) / Double(all))
                }.padding(.horizontal,18).padding(.vertical,13)
            }.buttonStyle(.plain).modifier(GlassShape(shape:RoundedRectangle(cornerRadius:24,style:.continuous)))
        }
    }
    private var dock:some View { MeshDock(hub:hub,go:way.grow) }
}

/// One low glass surface keeps the network visible. Page transitions start
/// from the tapped control's real bounds, even when the commands wrap.
private struct MeshDock:View {
    let hub:MeshHub, go:(MeshPage,CGRect)->Void
    @State private var spots:[String:CGRect] = [:]
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var type
    @State private var width:CGFloat = 0
    private var columns:Int {
        if type.isAccessibilitySize { return 2 }
        return width >= (type >= .xLarge ? 480 : 358) ? 6 : 3
    }
    var body:some View {
        VStack(spacing:0) {
            let primary = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing:0)) : AnyLayout(HStackLayout(spacing:0))
            primary {
                talks
                if !type.isAccessibilitySize { Rectangle().fill(.white.opacity(0.15)).frame(width:1,height:36) }
                internet
            }
            Rectangle().fill(.white.opacity(0.14)).frame(height:1).padding(.horizontal,12)
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:44),spacing:0),count:columns),spacing:6) {
            shortcut("shippingbox",meshText("Shelf"),part:part) { go(.shelf,spots["shippingbox"] ?? .zero) }
            shortcut("tincan",meshText("Ask"),lit:!hub.minds.isEmpty) { go(.ask(hub.minds.first?.id ?? ""),spots["tincan"] ?? .zero) }
            shortcut("mailbox",meshText("Mailbox"),lit:!hub.map.mail.isEmpty) { go(.mailbox,spots["mailbox"] ?? .zero) }
            shortcut("blocks",meshText("Chains"),lit:hub.chain.chains.values.contains(where:\.syncing)) { go(.chains,spots["blocks"] ?? .zero) }
            shortcut("antenna",meshText("Stations"),lit:!StarMesh.shared.stations.lives.isEmpty || !StarMesh.shared.stations.asks.isEmpty) { go(.stations,spots["antenna"] ?? .zero) }
            shortcut("person.text.rectangle",meshText("My card")) { go(.card,spots["person.text.rectangle"] ?? .zero) }
            }.padding(.top,10).padding(.bottom,12)
        }
        .padding(.horizontal,6)
        .background(LinearGradient(colors:[Color.black.opacity(0.20),Color.black.opacity(0.42)],startPoint:.top,endPoint:.bottom),in:RoundedRectangle(cornerRadius:32,style:.continuous))
        .glassEffect(.regular,in:RoundedRectangle(cornerRadius:32,style:.continuous))
        .onGeometryChange(for:CGFloat.self) { $0.size.width } action:{ width = $0 }
    }
    /// One touch opens the page; what stands here is what is really so.
    private var internet:some View {
        let gate = StarMesh.shared.gate, exits = hub.map.nodes.values.count { $0.exit != nil && $0.steps != nil }
        return Button { TouchFeedback.shared.play(.confirm); go(.internet,spots["globe"] ?? .zero) } label:{
            HStack(spacing:11) {
                Mark(name:"globe",size:25).foregroundStyle(gate.state == .on || exits > 0 ? SheetKit.tint : SheetKit.ink)
                VStack(alignment:.leading,spacing:2) {
                    Text(meshText("Internet")).font(.face(.headline)).lineLimit(1).minimumScaleFactor(0.8)
                    Text(gate.state == .on ? MeshNames.speed(gate.report.downRate) : gate.active ? meshText("Searching") : hub.guests > 0 ? meshText("Used by %lld",hub.guests) : exits > 0 ? meshText("Available") : hub.settings.terms.on ? meshText("Sharing") : meshText("None nearby")).font(.face(.footnote)).foregroundStyle(.white.opacity(0.66)).lineLimit(1).minimumScaleFactor(0.8).contentTransition(.opacity)
                }
                Spacer(minLength:0)
            }.padding(.horizontal,14).frame(maxWidth:.infinity,minHeight:78).contentShape(Rectangle())
        }.buttonStyle(.plain).onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action:{ spots["globe"] = $0 }.accessibilityElement(children:.combine)
    }
    /// How far the running transfers are, together.
    private var part:Double? {
        let live = hub.getting.filter { $0.state != .done }, all = live.reduce(Int64(0)) { $0 + $1.parcel.bytes }
        return all > 0 ? Double(live.reduce(Int64(0)) { $0 + $1.done }) / Double(all) : nil
    }
    private var talks:some View {
        Button { TouchFeedback.shared.play(.confirm); go(.talks,spots["talks"] ?? .zero) } label:{
            HStack(spacing:12) {
                ZStack {
                    if hub.unread > 0 { Circle().fill(SheetKit.tint); Text(hub.unread,format:.number).font(.face(.body,.semibold)).foregroundStyle(SheetKit.onTint).minimumScaleFactor(0.6).padding(4).contentTransition(.numericText()) }
                    else { Mark(name:"bubble.left.and.bubble.right",size:25) }
                }.frame(width:38,height:38)
                VStack(alignment:.leading,spacing:2) {
                    Text(meshText("Chats")).font(.face(.headline)).lineLimit(1)
                    ViewThatFits(in:.horizontal) { ForEach(latest,id:\.self) { Text(verbatim:$0).lineLimit(1) } }.font(.face(.footnote)).foregroundStyle(.white.opacity(0.66)).contentTransition(.opacity)
                }
                Spacer(minLength:0)
            }.padding(.horizontal,10).frame(maxWidth:.infinity,minHeight:78).contentShape(Rectangle())
        }.buttonStyle(.plain).onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action:{ spots["talks"] = $0 }.animation(still ? nil : .snappy(duration:0.3),value:hub.unread).accessibilityElement(children:.combine)
    }
    /// With the name in front where there is room for it, else only the words.
    private var latest:[String] {
        guard let chat = (hub.requests + hub.talks).max(by:{ $0.last < $1.last }), let entry = chat.entries.last else { return [meshText("Write to someone near")] }
        let words = MeshNames.line(entry).replacing("\n",with:" ")
        return [hub.title(chat) + ": " + words,words]
    }
    private func shortcut(_ icon:String,_ title:String,part:Double? = nil,lit:Bool = false,_ action:@escaping ()->Void) -> some View {
        Button { TouchFeedback.shared.play(.confirm); action() } label:{
            VStack(spacing:6) {
                Mark(name:icon,size:22).foregroundStyle(lit ? Night.warm : SheetKit.ink).frame(width:36,height:32)
                    .shadow(color:lit ? Night.ember : .clear,radius:7)
                    .overlay { if let part { Circle().inset(by:2).trim(from:0,to:max(0.02,part)).stroke(SheetKit.tint,style:.init(lineWidth:2.6,lineCap:.round)).rotationEffect(.degrees(-90)).animation(.linear(duration:0.9),value:part) } }
                    .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action:{ spots[icon] = $0 }
                Text(title).font(.face(.caption,.medium)).foregroundStyle(.white.opacity(0.86)).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.82)
            }.frame(maxWidth:.infinity,minHeight:52).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityElement(children:.ignore).accessibilityLabel(title).accessibilityAddTraits(.isButton)
            .accessibilityValue(part.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "")
    }
}
struct MeshMeter:View {
    let part:Double
    var body:some View { GeometryReader { box in Capsule().fill(SheetKit.ink.opacity(0.14)).overlay(alignment:.leading) { Capsule().fill(SheetKit.tint).frame(width:max(4,box.size.width * min(1,part))) } }.frame(height:4).animation(.linear(duration:0.9),value:part).accessibilityValue(Text(part,format:.percent.precision(.fractionLength(0)))) }
}

/// What is known about one device, and what can be done with it.
private struct MeshNodeCard:View {
    let hub:MeshHub, node:MeshMap.Node, close:()->Void
    @Environment(\.meshWay) private var way
    var body:some View {
        let person = hub.person(at:node)
        VStack(alignment:.leading,spacing:14) {
            HStack(alignment:.top,spacing:12) {
                VStack(alignment:.leading,spacing:4) {
                    HStack(spacing:7) { Text(MeshNames.title(hub,node)).font(.face(.title3,.semibold)).lineLimit(1); if person?.trust == .verified { Mark(name:"checkmark.seal.fill",size:17).foregroundStyle(SheetKit.tint).accessibilityLabel(meshText("Verified")) } }
                    Text(road).font(.face(.footnote)).foregroundStyle(.white.opacity(0.68)).fixedSize(horizontal:false,vertical:true)
                }
                Spacer(minLength:0)
                Button(action:close) { Mark(name:"xmark",size:16).frame(width:40,height:40).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(L10n.string("Close",table:.common)).padding(.top,-8).padding(.trailing,-10)
            }
            let shelf = hub.shelves[node.id] ?? []
            let suite = hub.map.seals[node.id]
            if !node.gives.mind.isEmpty || !shelf.isEmpty || node.exit != nil || suite != nil {
                VStack(alignment:.leading,spacing:7) {
                    if let suite { fact("lock.shield",meshText("Quantum-safe, %@",suite.cipher)) }
                    if let sign = node.exit { fact("globe",meshText("Shares its internet, %@",MeshNames.way(sign.way))) }
                    if !node.gives.mind.isEmpty { fact("sparkles",meshText("Lends %@",node.gives.mind)) }
                    if !shelf.isEmpty { fact("shippingbox",shelf.count == 1 ? shelf[0].title : meshText("%lld things on the shelf",shelf.count)) }
                }
            }
            HStack(spacing:10) {
                if let card = node.card {
                    button(meshText("Message"),true) { if person?.trusted != true { hub.add(card,node.id,node.box) }; way.go(.talk(card.id)) }
                    button(meshText("Details")) { if person == nil { hub.add(card,node.id,node.box,trust:.stranger) }; way.go(.person(card.id)) }
                } else if let id = node.known { button(meshText("Message"),true) { way.go(.talk(id)) }; button(meshText("Details")) { way.go(.person(id)) } }
                else { Text(meshText("This device keeps its name to itself. It only passes things on.")).font(.face(.footnote)).foregroundStyle(.white.opacity(0.68)) }
                if !node.gives.mind.isEmpty { button(meshText("Ask")) { way.go(.ask(node.id)) } }
                if node.exit != nil { button(meshText("Internet")) { way.go(.internet) } }
            }
        }.padding(20).modifier(GlassShape(shape:RoundedRectangle(cornerRadius:30,style:.continuous)))
    }
    private var road:String {
        guard let path = hub.map.ways[node.id], path.count > 1 else { return MeshNames.detail(node) }
        if path.count == 2 { return meshText("Connected directly over %@",MeshNames.name(hub.map.links[node.id] ?? .wifi)) }
        let by = path.dropFirst().dropLast().map { hub.map.nodes[$0].map { MeshNames.title(hub,$0) } ?? "" }
        return meshText("Through %@",by.formatted(.list(type:.and)))
    }
    private func fact(_ icon:String,_ text:String) -> some View { HStack(spacing:10) { Mark(name:icon,size:18).foregroundStyle(SheetKit.tint); Text(text).font(.face(.subheadline)).lineLimit(1) } }
    private func button(_ title:String,_ main:Bool = false,_ action:@escaping ()->Void) -> some View {
        Button(action:action) { Text(title).font(.face(.subheadline,.semibold)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(main ? SheetKit.onTint : SheetKit.ink).frame(maxWidth:.infinity,minHeight:46).background(main ? SheetKit.tint : SheetKit.ink.opacity(0.12),in:Capsule()) }.buttonStyle(.plain)
    }
}

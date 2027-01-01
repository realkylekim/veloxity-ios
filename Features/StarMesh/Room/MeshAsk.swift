import SwiftUI
import UIKit

/// Talking to a model that runs on someone else's device.
final class MeshAskController:MeshTranscript {
    @MainActor @Observable final class Talk {
        var address:MeshAddress
        var turns:[LocalTurn] = []
        var writing:LocalTurn?
        var note = ""
        @ObservationIgnored var work:Task<Void,Never>?
        init(_ address:MeshAddress) { self.address = address }
        var choosing = false
        @ObservationIgnored private var saved:[MeshAddress:(turns:[LocalTurn],note:String,draft:String)] = [:]

        /// A disappearing peer must never redirect this conversation to a different device.
        func node(_ hub:MeshHub) -> MeshMap.Node? {
            guard hub.running, let node = hub.map.nodes[address], node.steps != nil, !node.gives.mind.isEmpty else { return nil }
            return node
        }

        func select(_ next:MeshAddress,draft:String) -> String {
            guard next != address, work == nil else { return draft }
            saved[address] = (turns,note,draft)
            address = next
            let prior = saved.removeValue(forKey:next)
            turns = prior?.turns ?? []
            note = prior?.note ?? ""
            return prior?.draft ?? ""
        }
    }
    private let talk:Talk
    init(_ address:MeshAddress,_ way:MeshWay) { talk = Talk(address); super.init(way) }
    required init?(coder:NSCoder) { fatalError() }

    override var articles:Bool { true }
    override var busy:Bool { talk.work != nil }
    override var writable:Bool { talk.node(hub) != nil || talk.writing != nil }
    override var fillsOpening:Bool { true }
    override func header() -> AnyView { AnyView(AskBar(talk:talk)) }
    override func corner() -> AnyView? {
        AnyView(AskChoice(talk:talk) { [weak self] id in
            guard let self, !busy, hub.minds.contains(where:{ $0.id == id }) else { return }
            dock.textView.text = talk.select(id,draft:dock.textView.text ?? "")
            say("")
            updateDock()
            refresh()
        })
    }
    override func footer() -> AnyView { AnyView(AskUnavailable(talk:talk)) }
    override func opening() -> AnyView { AnyView(AskDoor(talk:talk)) }
    override func viewDidLoad() { super.viewDidLoad(); dock.wordsOnly = true; dock.recipient = meshText("Ask anything"); updateDock() }
    override func viewDidDisappear(_ animated:Bool) { super.viewDidDisappear(animated); talk.work?.cancel() }
    override func content() -> [MeshLine] {
        var out = talk.turns.map { MeshLine(turn:$0) }
        if let writing = talk.writing { out.append(MeshLine(turn:writing,fate:talk.note.isEmpty ? nil : talk.note,writing:true)) }
        else if !out.isEmpty, !talk.note.isEmpty { out[out.count - 1].fate = talk.note }
        // The planet makes room for the words.
        if viewIfLoaded?.window != nil { way.stage(out.isEmpty ? .ground : .gone) }
        return out
    }
    override func commands(_ index:Int) -> [PaletteItem] { [copyItem(lines[index].turn)].compactMap { $0 } }
    override func send() {
        if let work = talk.work { TouchFeedback.shared.play(.cancel); work.cancel(); return }
        let words = (dock.textView.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        guard !words.isEmpty, let node = talk.node(hub) else { return }
        lift(words,[]) {
            let turn = LocalTurn(role:"user",content:words)
            talk.turns.append(turn); talk.note = ""; talk.writing = LocalTurn(role:"assistant",content:"")
            ask(node)
            return turn.id
        }
        updateDock()
    }
    private func ask(_ node:MeshMap.Node) {
        let talk = talk, asked = talk.turns.suffix(12).map { MeshMindWord.Turn(mine:$0.role == "user",text:$0.content) }
        func keep(_ text:String) { if var turn = talk.writing, !text.isEmpty { turn.content = text; talk.turns.append(turn) }; talk.writing = nil }
        talk.work = Task { [hub,weak self] in
            defer { talk.work = nil; self?.updateDock() }
            do {
                let out = try await hub.ask(node.id,rules:"",turns:asked,limit:768) { now,place in talk.writing?.content = now; talk.note = place.map { meshText("%lld before you",$0) } ?? "" }
                keep(out.text)
                talk.note = out.seconds > 0 ? meshText("%1$@, %2$@ words of the model per second",out.model,(Double(out.tokens) / out.seconds).formatted(.number.precision(.fractionLength(0)))) : out.model
            } catch let no as MeshMindWord.Refusal { keep(talk.writing?.content ?? ""); talk.note = meshText(no) }
            catch { keep(talk.writing?.content ?? ""); talk.note = "" }
        }
    }
}

private struct AskBar:View {
    let talk:MeshAskController.Talk
    @State private var hub = StarMesh.shared.hub
    var body:some View {
        let peer = talk.node(hub)
        MeshBar(title:meshText("Ask"),detail:talk.turns.isEmpty ? "" : peer.map { meshText("On %@",MeshNames.title(hub,$0)) } ?? "")
    }
}

private struct AskChoice:View {
    @Bindable var talk:MeshAskController.Talk
    let choose:(MeshAddress)->Void
    @State private var hub = StarMesh.shared.hub
    var body:some View {
        ZStack {
            if !hub.minds.isEmpty {
                RoundGlass("slider.horizontal.3",label:meshText("Choose a model")) { talk.choosing = true }
                    .disabled(talk.writing != nil)
            }
        }
        .sheet(isPresented:$talk.choosing) {
            SheetPage(title:meshText("Choose a model"),close:{ talk.choosing = false }) {
                if hub.minds.isEmpty { Text(meshText("Nobody nearby lends a model")).foregroundStyle(Night.soft) }
                ForEach(hub.minds) { node in
                    Button {
                        choose(node.id)
                        talk.choosing = false
                        TouchFeedback.shared.play(.detent)
                    } label:{
                        HStack(spacing:14) {
                            VStack(alignment:.leading,spacing:5) {
                                Text(verbatim:node.gives.mind).font(.face(.headline)).foregroundStyle(Night.warm)
                                Text(meshText("On %@",MeshNames.title(hub,node))).font(.face(.subheadline)).foregroundStyle(Night.soft)
                            }.multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                            Spacer(minLength:0)
                            if talk.address == node.id { Mark(name:"checkmark",size:20).foregroundStyle(Night.ember) }
                        }.frame(maxWidth:.infinity,minHeight:52).contentShape(Rectangle())
                    }.buttonStyle(NightPress()).accessibilityAddTraits(talk.address == node.id ? [.isSelected] : [])
                    if node.id != hub.minds.last?.id { Rectangle().fill(Night.line).frame(height:1) }
                }
                if !talk.turns.isEmpty { Text(meshText("Choose another device to start a separate chat.")).font(.face(.footnote)).foregroundStyle(Night.soft) }
            }.preferredColorScheme(.dark)
        }
    }
}

private struct AskUnavailable:View {
    let talk:MeshAskController.Talk
    @State private var hub = StarMesh.shared.hub
    var body:some View {
        if !talk.turns.isEmpty, talk.node(hub) == nil {
            VStack(spacing:12) {
                Text(meshText("The device whose model you use is not nearby.")).font(.face(.body)).foregroundStyle(Night.warm)
                if !hub.minds.isEmpty {
                    NightButton(title:meshText("Choose a model"),quiet:true) { talk.choosing = true }
                }
            }.multilineTextAlignment(.center).padding(18)
        }
    }
}

/// The model sits above its actual position on the planet. The privacy controls stay
/// within the space left by the composer, including when the keyboard is present.
private struct AskDoor:View {
    let talk:MeshAskController.Talk
    @State private var hub = StarMesh.shared.hub
    @State private var loan = NearbyModel.loan
    @Environment(\.meshWay) private var way
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.layoutDirection) private var direction

    var body:some View {
        let node = talk.node(hub)
        GeometryReader { box in
            let width = min(940,max(1,box.size.width - 36))
            let wide = width >= 500 && !type.isAccessibilitySize
            let height = max(0,box.size.height - 20)
            let center = way.seat.place.middle
            let shift = min(center,1 - center) * 0.56 * width / max(1,box.size.width)
            let middle = wide ? center + (direction == .rightToLeft ? shift : -shift) : center
            ScrollView {
                if wide {
                    HStack(alignment:.center,spacing:24) {
                        VStack(spacing:12) {
                            identity(node)
                            sky(node,middle).frame(minHeight:height < 270 ? 12 : 96)
                            route(node)
                        }.frame(width:width * 0.43).frame(minHeight:height)
                        controls(node)
                    }.frame(width:width)
                } else {
                    VStack(spacing:14) {
                        identity(node)
                        sky(node,middle).frame(minHeight:height < 440 ? 8 : 78)
                        route(node)
                        controls(node)
                    }.frame(width:min(490,width)).frame(minHeight:height)
                }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)
        }
        .onAppear { loan = NearbyModel.loan }
        .onReceive(NotificationCenter.default.publisher(for:IntelligencePolicy.changed)) { _ in loan = NearbyModel.loan }
    }

    private func sky(_ node:MeshMap.Node?,_ middle:CGFloat) -> some View {
        MeshSkyView(chosen:.constant(node?.id),middle:middle)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .accessibilityHidden(true)
    }

    private func identity(_ node:MeshMap.Node?) -> some View {
        VStack(spacing:7) {
            if let node {
                Text(meshText("On %@",MeshNames.title(hub,node)))
                    .font(.face(.subheadline,.medium)).foregroundStyle(Night.warm.opacity(0.82))
                Text(verbatim:node.gives.mind)
                    .font(.face(.title2,.semibold)).foregroundStyle(Night.warm)
                    .accessibilityAddTraits(.isHeader)
            } else {
                let initial = hub.minds.isEmpty ? meshText("Nobody nearby lends a model") : meshText("Nearby")
                Text(talk.address.isEmpty ? initial : meshText("The device whose model you use is not nearby."))
                    .font(.face(.title2,.semibold)).foregroundStyle(Night.warm).accessibilityAddTraits(.isHeader)
            }
        }.fixedSize(horizontal:false,vertical:true).multilineTextAlignment(.center)
        // The horizon can sit immediately behind a wrapped model name.
            .shadow(color:Night.paper.opacity(0.95),radius:2,y:1)
            .background {
                Ellipse().fill(Night.paper.opacity(0.48)).blur(radius:18)
                    .padding(.horizontal,-12).padding(.vertical,-6).allowsHitTesting(false)
            }
            .frame(maxWidth:.infinity).padding(.top,6)
    }

    @ViewBuilder private func route(_ node:MeshMap.Node?) -> some View {
        if let node {
            HStack(spacing:8) {
                Mark(name:"point.3.connected.trianglepath.dotted",size:17).foregroundStyle(Night.ember)
                Text(MeshNames.detail(node)).foregroundStyle(Night.warm)
            }.font(.face(.subheadline,.medium)).fixedSize(horizontal:false,vertical:true)
                .multilineTextAlignment(.center).shadow(color:Night.paper,radius:5)
        }
    }

    private func controls(_ node:MeshMap.Node?) -> some View {
        VStack(alignment:.leading,spacing:16) {
            if let node {
                privacy(node)
            } else if !hub.minds.isEmpty {
                NightButton(title:meshText("Choose a model")) { talk.choosing = true }
            } else {
                Text(hub.settings.mind == .nobody ? meshText("As soon as a device around you does, its light appears here and you can ask. You can begin and lend yours.") : meshText("Yours is lent. As soon as another device does the same, its light appears here and you can ask."))
                    .font(.face(.body)).foregroundStyle(Night.warm)
                if hub.settings.mind == .nobody {
                    NightButton(title:StarMesh.model == nil ? meshText("Set up lending") : meshText("Lend mine to people I know")) {
                        TouchFeedback.shared.play(.confirm)
                        if StarMesh.model == nil { way.go(.rules) } else { hub.settings.mind = .known }
                    }
                }
            }
            if loan != nil, !using(node) {
                Button(meshText("Stop using a nearby model for my chats")) { setLoan(nil) }
                    .font(.face(.subheadline,.medium)).foregroundStyle(Night.ember)
                    .multilineTextAlignment(.leading).frame(minHeight:44)
            }
        }
        .fixedSize(horizontal:false,vertical:true)
        .padding(20)
        .frame(maxWidth:.infinity,alignment:.leading)
        .background(Night.paper.opacity(0.48),in:RoundedRectangle(cornerRadius:28,style:.continuous))
        .background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:28,style:.continuous))
        .overlay { RoundedRectangle(cornerRadius:28,style:.continuous).strokeBorder(Night.line,lineWidth:0.75) }
    }

    @ViewBuilder private func privacy(_ node:MeshMap.Node) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:10) {
            Mark(name:"lock.fill",size:16).foregroundStyle(Night.ember)
            Text(meshText("Messages are encrypted in transit to %@. The device owner can read them.",MeshNames.title(hub,node)))
                .font(.face(.subheadline)).foregroundStyle(Night.warm).lineSpacing(2)
        }
        if hub.person(at:node)?.trusted == true {
            Rectangle().fill(Night.line).frame(height:1)
            VStack(alignment:.leading,spacing:7) {
                Toggle(isOn:Binding(get:{ using(node) },set:{ setLoan($0 ? node : nil) })) {
                    Text(meshText("Use this model for my chats")).font(.face(.body,.semibold)).foregroundStyle(Night.warm)
                }.tint(Night.ember).frame(minHeight:44)
                Text(meshText("Only chat text goes to this device. Memories, files and health data stay here."))
                    .font(.face(.footnote)).foregroundStyle(Night.warm.opacity(0.77)).lineSpacing(2)
            }
        }
    }

    private func using(_ node:MeshMap.Node?) -> Bool {
        guard let node, let loan, let person = hub.person(at:node), person.trusted else { return false }
        return person.id == loan.peerID && loan.name == node.gives.mind
    }
    private func setLoan(_ node:MeshMap.Node?) {
        if let node, talk.node(hub) != node { return }
        StarMesh.shared.borrow(node)
        loan = NearbyModel.loan
        TouchFeedback.shared.play(.confirm)
    }
}

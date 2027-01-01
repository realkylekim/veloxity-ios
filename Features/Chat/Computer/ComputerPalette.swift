import SwiftUI
import UIKit

/// One thing that can be done with a computer, found by typing a part of its name.
struct PaletteDeed:Identifiable {
    let id:String, group:String, title:String
    var detail = "", icon = "command", image:UIImage?
    let run:()->Void
}
/// How well a few letters fit a name: letters in their order are enough, whole words and beginnings are better.
enum PaletteMatch {
    static func score(_ query:String,_ text:String) -> Int? {
        func plain(_ text:String) -> [Character] { Array(text.folding(options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],locale:nil)) }
        let want = plain(query).filter { $0 != " " }, have = plain(text)
        guard !want.isEmpty else { return 0 }
        guard want.count <= have.count else { return nil }
        var best:Int?
        for start in have.indices where have[start] == want[0] {
            var at = start, total = 0, last = start - 1
            for letter in want {
                while at < have.count, have[at] != letter { at += 1 }
                guard at < have.count else { total = -1; break }
                let begins = at == 0 || !have[at - 1].isLetter && !have[at - 1].isNumber
                total += 4 + (at == last + 1 ? 6 : -min(3,at - last)) + (begins ? 8 : 0) + (at == 0 ? 4 : 0)
                last = at; at += 1
            }
            if total > 0 { best = max(best ?? 0,total) } else { break }
        }
        return best.map { $0 * 100 - have.count }
    }
}

@MainActor final class PaletteModel:ObservableObject {
    @Published var text = "" { didSet { if text != oldValue { search() } } }
    @Published private(set) var deeds:[PaletteDeed] = []
    @Published var chosen = 0
    @Published private(set) var searching = false
    var close:()->Void = {}
    private let all:()->[PaletteDeed], typed:(String)->[PaletteDeed], slow:(String) async -> [PaletteDeed]
    private var job:Task<Void,Never>?
    private static let key = "computer.palette.recent"

    init(all:@escaping ()->[PaletteDeed],typed:@escaping (String)->[PaletteDeed],slow:@escaping (String) async -> [PaletteDeed]) { self.all = all; self.typed = typed; self.slow = slow; search() }
    private func search() {
        let words = text.trimmingCharacters(in:.whitespaces), recent = UserDefaults.standard.stringArray(forKey:Self.key) ?? []
        func lately(_ id:String) -> Int { recent.firstIndex(of:id).map { 900 - $0 * 60 } ?? 0 }
        let every = all()
        if words.isEmpty { deeds = every.enumerated().sorted { (lately($0.element.id),-$0.offset) > (lately($1.element.id),-$1.offset) }.map(\.element) }
        else { deeds = every.compactMap { deed in PaletteMatch.score(words,deed.title).map { (deed,$0 + lately(deed.id) / 2) } }.sorted { $0.1 > $1.1 }.map(\.0) + typed(words) }
        chosen = 0
        job?.cancel(); searching = false
        guard words.count > 1 else { return }
        job = Task { [weak self] in
            try? await Task.sleep(for:.milliseconds(260)); guard !Task.isCancelled, let self else { return }
            searching = true
            let more = await slow(words)
            guard !Task.isCancelled else { return }
            searching = false; deeds += more
        }
    }
    func move(_ by:Int) { guard !deeds.isEmpty else { return }; chosen = (chosen + by + deeds.count) % deeds.count; TouchFeedback.shared.play(.traitTick) }
    func run(_ at:Int? = nil) {
        guard let deed = deeds.indices.contains(at ?? chosen) ? deeds[at ?? chosen] : nil else { return }
        var recent = UserDefaults.standard.stringArray(forKey:Self.key) ?? []
        // Only names of things are kept, never what was typed.
        if !deed.id.hasPrefix("typed.") { recent.removeAll { $0 == deed.id }; recent.insert(deed.id,at:0); UserDefaults.standard.set(Array(recent.prefix(12)),forKey:Self.key) }
        TouchFeedback.shared.play(.confirm); close(); deed.run()
    }
}

struct ComputerPalette:View {
    @ObservedObject var model:PaletteModel
    @FocusState private var writing:Bool
    private let ink = Color(uiColor:TideTheme.ink.color), soft = Color(uiColor:TideTheme.secondary.color)
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                Image(icon:"magnifyingglass").foregroundStyle(soft)
                TextField(ComputerAgent.say("Ask or search"),text:$model.text).font(.face(.body)).focused($writing).submitLabel(.go).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .onSubmit { model.run() }
                    .onKeyPress(.upArrow) { model.move(-1); return .handled }
                    .onKeyPress(.downArrow) { model.move(1); return .handled }
                    .onKeyPress(.escape) { model.close(); return .handled }
                    .accessibilityIdentifier("palette.search")
                if model.searching { ProgressView() }
                Button { if model.text.isEmpty { model.close() } else { model.text = "" } } label:{ Image(icon:"xmark").frame(width:44,height:44).contentShape(Rectangle()) }.accessibilityLabel(L10n.string(model.text.isEmpty ? "Close" : "Clear",table:.common))
            }.padding(.leading,18).padding(.trailing,6).frame(minHeight:58)
            Rectangle().fill(ink.opacity(0.1)).frame(height:1)
            ScrollViewReader { place in
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:2) {
                        ForEach(Array(model.deeds.prefix(60).enumerated()),id:\.element.id) { at,deed in
                            if at == 0 || model.deeds[at - 1].group != deed.group, model.text.isEmpty || at == 0 { Text(verbatim:model.text.isEmpty ? deed.group : ComputerAgent.say("Results")).font(.face(.footnote)).foregroundStyle(soft).padding(.horizontal,12).padding(.top,at == 0 ? 2 : 12).padding(.bottom,2).accessibilityAddTraits(.isHeader) }
                            Button { model.run(at) } label:{ row(deed,at == model.chosen) }.buttonStyle(.plain).id(at)
                        }
                        if model.deeds.isEmpty { Text(ComputerAgent.say("Nothing was found.")).font(.face(.subheadline)).foregroundStyle(soft).frame(maxWidth:.infinity).padding(.vertical,28) }
                    }.padding(8)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of:model.chosen) { _,next in place.scrollTo(next) }
            }
        }
        .foregroundStyle(ink)
        .onAppear { writing = true }
    }
    private func row(_ deed:PaletteDeed,_ on:Bool) -> some View {
        HStack(spacing:12) {
            Group { if let image = deed.image { Image(uiImage:image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:4,style:.continuous)) } else { Image(icon:deed.icon) } }.frame(width:32,height:30)
            VStack(alignment:.leading,spacing:1) {
                Text(verbatim:deed.title).font(.face(.body)).lineLimit(1)
                if !deed.detail.isEmpty { Text(verbatim:deed.detail).font(.face(.caption)).foregroundStyle(soft).lineLimit(1).truncationMode(.middle) }
            }
            Spacer(minLength:0)
        }
        .padding(.horizontal,10).padding(.vertical,6).frame(maxWidth:.infinity,minHeight:46,alignment:.leading)
        .background(ink.opacity(on ? 0.12 : 0),in:RoundedRectangle(cornerRadius:12,style:.continuous)).contentShape(Rectangle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The glass it lies on: in the middle where there is room, and right above the keyboard where there is little.
final class PaletteBox:UIView {
    private let glass = UIVisualEffectView(effect:glassMaterial()), shade = UIControl()
    private var host:UIHostingController<ComputerPalette>?, model:PaletteModel?
    private(set) var on = false
    var closed:(()->Void)?
    var area = CGRect.zero { didSet { if area != oldValue, on { UIView.animate(withDuration:0.26,delay:0,options:[.beginFromCurrentState,.curveEaseOut]) { self.seat() } } } }
    init() {
        super.init(frame:.zero)
        overrideUserInterfaceStyle = .dark; isHidden = true; accessibilityViewIsModal = true
        shade.addAction(UIAction { [weak self] _ in self?.close() },for:.touchUpInside); shade.backgroundColor = UIColor.black.withAlphaComponent(0.25); shade.isAccessibilityElement = false
        if UIAccessibility.isReduceTransparencyEnabled { glass.contentView.backgroundColor = TideTheme.floating.color }
        glass.contentView.clipsToBounds = true; glass.contentView.layer.cornerCurve = .continuous; glass.contentView.layer.cornerRadius = 28; glass.roundGlass(28)
        addSubview(shade); addSubview(glass)
    }
    required init?(coder:NSCoder) { fatalError() }
    private func seat() {
        shade.frame = bounds
        let wide = min(620,area.width - 16), roomy = area.width > 660 && area.height > 420, high = min(460,area.height - 16)
        glass.bounds = CGRect(x:0,y:0,width:wide,height:max(120,high)); glass.center = CGPoint(x:area.midX,y:roomy ? area.minY + max(8,(area.height - high) * 0.3) + high / 2 : area.minY + 8 + high / 2); host?.view.frame = glass.bounds
    }
    override func layoutSubviews() { super.layoutSubviews(); if glass.transform == .identity { seat() } }
    func open(_ model:PaletteModel) {
        guard !on else { return }
        on = true; isHidden = false; self.model = model; model.close = { [weak self] in self?.close() }
        let made = UIHostingController(rootView:ComputerPalette(model:model)); made.view.backgroundColor = .clear; made.safeAreaRegions = []
        host?.view.removeFromSuperview(); host = made; glass.contentView.addSubview(made.view)
        glass.transform = .identity; seat(); shade.alpha = 0; glass.alpha = 0
        if !UIAccessibility.isReduceMotionEnabled { glass.transform = CGAffineTransform(scaleX:0.94,y:0.94) }
        TouchFeedback.shared.play(.expand)
        UIView.animate(withDuration:0.26,delay:0,usingSpringWithDamping:0.9,initialSpringVelocity:0,options:[.allowUserInteraction]) { self.shade.alpha = 1; self.glass.alpha = 1; self.glass.transform = .identity }
    }
    func close() {
        guard on else { return }
        on = false; endEditing(true); closed?()
        UIView.animate(withDuration:0.16,delay:0,options:[.beginFromCurrentState,.curveEaseOut]) { self.shade.alpha = 0; self.glass.alpha = 0 } completion:{ _ in guard !self.on else { return }; self.isHidden = true; self.host?.view.removeFromSuperview(); self.host = nil; self.model = nil }
    }
    override func accessibilityPerformEscape() -> Bool { close(); return true }
}

extension ComputerPanel {
    func palette() {
        guard !finder.on else { finder.close(); return }
        guard let session, level == .full else { return }
        if phase != .person { take() }
        _ = hands.resignFirstResponder(); drawer.close(); helm.show(.grip); field.overview(false)
        finder.frame = bounds; finder.area = finderRoom
        finder.open(PaletteModel(all:{ [weak self] in self?.deeds(session) ?? [] },typed:{ [weak self] in self?.typed($0,session) ?? [] },slow:{ [weak self] in await self?.look(for:$0,session) ?? [] }))
    }
    private func deeds(_ session:ComputerSession) -> [PaletteDeed] {
        var all:[PaletteDeed] = []
        func add(_ group:String,_ id:String,_ title:String,_ icon:String,_ detail:String = "",_ image:UIImage? = nil,_ run:@escaping ()->Void) { all.append(PaletteDeed(id:id,group:say(group),title:title,detail:detail,icon:icon,image:image,run:run)) }
        if seamed {
            for one in field.order.reversed().compactMap({ field.windows[$0] }) where one.info.over == 0 { add("Open windows","window.\(one.id)",one.words,"macwindow",field.program(one.info)?.name ?? "",session.seam?.picture(one.id)?.image(most:96) ?? one.picture) { [weak self] in self?.field.show(one.id) } }
            for one in session.programs { add("Apps","program." + one.id,one.name,"square.grid.2x2",one.kind,SeamIcon.image(one,session.id,small:true)) { [weak self] in self?.field.start(one.id) } }
            if !field.solo {
                if let front = field.windows[field.front], !field.own(front.info) {
                    add("Arrange the window","do.full",say(front.spot == .full ? "Float freely" : "Full screen"),"arrow.up.left.and.arrow.down.right") { [weak self] in self?.field.act(front,.flip) }
                    for (spot,name) in [(field.plan.halves[0],field.plan.stacks ? "Upper half" : "Left half"),(field.plan.halves[1],field.plan.stacks ? "Lower half" : "Right half")] { add("Arrange the window","do.\(name)",say(name),field.plan.stacks ? "rectangle.tophalf.filled" : "rectangle.split.2x1") { [weak self] in self?.field.act(front,.spot(spot)) } }
                    if field.tiles.count > 1 { add("Arrange the window","do.two",say("Two beside each other"),"rectangle.split.2x1") { [weak self] in self?.field.lay(.two,front) } }
                    if field.tiles.count > 3, !field.plan.stacks { add("Arrange the window","do.four",say("Four quarters"),"square.grid.2x2") { [weak self] in self?.field.lay(.four,front) } }
                }
                add("Arrange the window","do.overview",say("All windows"),"rectangle.on.rectangle") { [weak self] in self?.field.overview(true) }
                for at in field.spaces.all.indices where at != field.spaces.current { add("Desktops","desktop.\(field.spaces.all[at].id)",field.spaces.title(at),"macwindow") { [weak self] in self?.field.go(at) } }
            }
        }
        all += clipDeeds(session)
        for one in ComputerBook.shared.all where one.id != session.id { add("Other computers","computer.\(one.id)",one.name,one.icon,ComputerText.system(one)) { ComputerScenes.possible ? ComputerScenes.open(one.id) : ComputerStage.shared.open(one.id) } }
        if session.link.abilities.contains(.terminal) { add("System","do.terminal",say("New terminal"),"terminal") { [weak self] in self?.run("",session) } }
        if session.link.abilities.contains(.files) { add("System","do.files",say("Files"),"folder") { [weak self] in self?.files() } }
        if session.link is LinuxLink { add("System","do.system",say("System"),"gearshape") { [weak self] in self?.system() } }
        if room_ != nil { for row in (try? DeviceSkills.read()) ?? [] { if row["enabled"] as? Bool != false, let name = row["name"] as? String { add("Skills","skill." + name,name,"wand.and.stars",row["description"] as? String ?? "") { [weak self] in self?.ask(ComputerAgent.say("Use the skill “%@” on this computer.",name)) } } } }
        return all
    }
    /// What was typed can be meant for the Dot, or be a command.
    private func typed(_ text:String,_ session:ComputerSession) -> [PaletteDeed] {
        var all:[PaletteDeed] = []
        if room_ != nil { all.append(PaletteDeed(id:"typed.ask",group:"",title:text,detail:say("Ask the Dot"),icon:"bubble.left") { [weak self] in self?.ask(text) }) }
        if session.link.abilities.contains(.terminal) { all.append(PaletteDeed(id:"typed.run",group:"",title:text,detail:say("Run in a terminal"),icon:"terminal") { [weak self] in self?.run(text,session) }) }
        return all
    }
    private func ask(_ text:String) { Task { [weak self] in guard let self else { return }; if await !tell(text) { news.show(say("There is no conversation open to write to."),stays:false) } } }
    private func run(_ text:String,_ session:ComputerSession) {
        Task { [weak self] in
            // It stays open afterwards, so that what it said can be read.
            let line = text.isEmpty ? "" : text + "; exec ${SHELL:-/bin/sh} -l"
            do { let made = try await ShellTools.open(line,session,ComputerAgent.person,title:text.isEmpty ? ComputerAgent.say("Terminal") : text); self?.look(.terminal(made.id)) } catch { self?.news.show(ComputerText.fault(error),stays:false) }
        }
    }
    private func look(for text:String,_ session:ComputerSession) async -> [PaletteDeed] {
        guard let agent = (session.link as? LinuxLink)?.agent, let found = try? await agent.call("file.search",["name":.text(text),"most":20],seconds:8) else { return [] }
        return found.items.compactMap { one in
            let path = one["path"].string; guard !path.isEmpty else { return nil }
            let folder = one["kind"].string == "folder", words = ["txt","md","json","csv","log","py","rs","js","ts","sh","c","h","html","css","xml","yml","yaml","toml","conf","ini"].contains((path as NSString).pathExtension.lowercased())
            // Words open in the editor. Everything else is shown where it lies.
            let with = words && !folder ? "org.xfce.mousepad" : "pcmanfm", what = folder || words ? path : (path as NSString).deletingLastPathComponent
            return PaletteDeed(id:"typed.file." + path,group:"",title:(path as NSString).lastPathComponent,detail:path,icon:folder ? "folder" : "doc") { Task { _ = try? await agent.call("app.open",["name":.text(with),"file":.text(what)],seconds:20) } }
        }
    }
    var finderRoom:CGRect {
        let free = free; var room = CGRect(x:free.left,y:free.top + 8,width:max(100,bounds.width - free.left - free.right),height:max(100,bounds.height - free.top - 8 - max(board,free.bottom)))
        // It never lies across the fold.
        if let half = field.halves.last { room = room.intersection(field.convert(half,to:self)) }
        return room
    }
}

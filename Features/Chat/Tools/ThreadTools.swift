import LocalAuthentication
import SwiftUI
import UIKit

func words(_ key:String) -> String { L10n.string(key,table:.personal) }

/// Opens the tools of one conversation over it.
extension NativeWorkspace {
    func presentTool<V:View>(_ short:Bool = false,_ make:(@escaping ()->Void)->V) {
        guard presentedViewController == nil else { return }
        view.endEditing(true)
        weak var held:UIViewController?
        let page = SheetKit.host(make { held?.dismiss(animated:true) },tall:!short,short:short)
        held = page
        TouchFeedback.shared.play(.expand)
        outermost.present(page,animated:true)
    }
    func showMemory() {
        ensureThread()
        presentTool { close in
            MemorySheet(chat:thread?.memory ?? "",everywhere:preference("memory"),uses:(try? archive?.preferences()["useMemory"] as? Bool) ?? false,
                        said:(thread?.turns ?? []).filter { $0.role == "user" }.map(\.content),close:close) { [weak self] chat,everywhere,uses in
                guard let self else { return }
                thread?.memory = chat.isEmpty ? nil : chat
                if thread?.turns.isEmpty == false || !chat.isEmpty { persist() }
                write(["memory":everywhere,"useMemory":uses])
            }
        }
    }
    func showInstructions() {
        ensureThread()
        let others = (archive?.threads ?? []).filter { $0.bot != true && $0.locked != true && $0.deleted == nil && $0.id != thread?.id && !$0.instruction.isEmpty && !$0.belongsToDesk }
        presentTool { close in
            InstructionSheet(chat:thread?.instruction ?? "",everywhere:preference("instructions"),
                             earlier:others.prefix(6).map { .init(title:$0.title,text:$0.instruction) },close:close) { [weak self] chat,everywhere in
                guard let self else { return }
                thread?.instruction = chat
                if thread?.turns.isEmpty == false || !chat.isEmpty { persist() }
                write(["instructions":everywhere])
            }
        }
    }
    enum Standing { case memory, instructions }
    /// The same sheets from Settings, where only the part for every chat applies.
    func showStanding(_ kind:Standing) {
        presentTool { close in
            switch kind {
            case .memory:
                AnyView(MemorySheet(chat:nil,everywhere:preference("memory"),uses:(try? archive?.preferences()["useMemory"] as? Bool) ?? false,said:[],close:close) { [weak self] _,everywhere,uses in
                    self?.write(["memory":everywhere,"useMemory":uses])
                    self?.reloadRoom()
                })
            case .instructions:
                AnyView(InstructionSheet(chat:nil,everywhere:preference("instructions"),earlier:[],close:close) { [weak self] _,everywhere in
                    self?.write(["instructions":everywhere])
                    self?.reloadRoom()
                })
            }
        }
    }
    private func preference(_ key:String) -> String { (try? archive?.preferences()[key] as? String) ?? "" }
    private func write(_ values:Object) {
        do { var all = try archive?.preferences() ?? [:]; all.merge(values) { _,new in new }; try archive?.preferences(all) }
        catch { status.text = Self.readableError(error) }
    }

    func showCitations() {
        let list = (archive?.threads ?? []).filter { $0.bot != true && $0.locked != true && $0.archived != true && $0.deleted == nil && $0.id != thread?.id && $0.citationTurn != nil }
            .sorted { $0.updated > $1.updated }
        presentTool { close in
            CiteSheet(threads:list,close:close) { [weak self] source,turns in
                close()
                self?.cite(source,turns)
            }
        }
    }
    func showTimeline(_ filter:Int = 0) {
        guard let turns = thread?.turns, !turns.isEmpty else { return }
        presentTool { close in
            TimelineSheet(turns:turns,filter:filter,close:close) { [weak self] id in
                close()
                guard let self, let index = thread?.turns.firstIndex(where:{ $0.id == id }) else { return }
                DispatchQueue.main.asyncAfter(deadline:.now() + 0.28) { self.reveal(index) }
            }
        }
    }
    func showProjectChoice() {
        ensureThread()
        let owner = archive?.attachments.owner
        let desk = ProjectDesk.shared
        if let owner, desk.owner != owner { try? desk.connect(owner) }
        presentTool { close in
            ProjectChoice(current:thread?.project,close:close) { [weak self] name in
                self?.thread?.project = name
                self?.persist()
                TouchFeedback.shared.play(.confirm)
                close()
            }
        }
    }
    func showLock() {
        presentTool(true) { close in
            LockSheet(title:thread?.title ?? "",close:close) { [weak self] in
                close()
                DispatchQueue.main.asyncAfter(deadline:.now() + 0.3) { self?.authorizeLock("Lock chat") }
            }
        }
    }
    /// Scrolls to a message and lets it answer with a small lift.
    func reveal(_ index:Int) {
        revealMessage(index)
        DispatchQueue.main.asyncAfter(deadline:.now() + (UIAccessibility.isReduceMotionEnabled ? 0.05 : 0.38)) { [weak self] in
            guard let cell = self?.table.cellForRow(at:IndexPath(row:index,section:0)) as? TurnCell else { return }
            cell.nudge()
        }
    }
}

// MARK: Instructions

struct InstructionSheet:View {
    struct Earlier:Identifiable { let id = UUID(); let title,text:String }
    @State private var tab:Int
    @State private var chat:String
    @State private var everywhere:String
    private let earlier:[Earlier], solo:Bool, close:()->Void, save:(String,String)->Void
    init(chat:String?,everywhere:String,earlier:[Earlier],close:@escaping ()->Void,save:@escaping (String,String)->Void) {
        _chat = State(initialValue:chat ?? ""); _everywhere = State(initialValue:everywhere); _tab = State(initialValue:chat == nil ? 1 : 0)
        solo = chat == nil; self.earlier = earlier; self.close = close; self.save = save
    }
    var body:some View {
        SheetPage(title:L10n.string("Instructions",table:.common),done:L10n.string("Done",table:.common),commit:{
            save(chat.trimmingCharacters(in:.whitespacesAndNewlines),everywhere.trimmingCharacters(in:.whitespacesAndNewlines))
            TouchFeedback.shared.play(.confirm)
            close()
        },close:close) {
            if !solo { TabsRow(titles:[words("This chat"),words("Every chat")],index:$tab) }
            Plate(note:words(tab == 0 ? "These come after the ones for every chat, so they win when the two disagree." : "Used in every new reply, in every chat.")) {
                SheetEditor(hint:words("How should replies sound, and what should they always take into account?"),text:tab == 0 ? $chat : $everywhere,least:190)
                    .id(tab)
                HStack {
                    Text("\((tab == 0 ? chat : everywhere).count) / 4000").font(.face(.footnote)).monospacedDigit().foregroundStyle(SheetKit.soft)
                    Spacer()
                    if !(tab == 0 ? chat : everywhere).isEmpty {
                        Button(words("Clear")) { if tab == 0 { chat = "" } else { everywhere = "" }; TouchFeedback.shared.play(.delete) }.font(.face(.footnote))
                    }
                }
                .padding(.horizontal,16).padding(.bottom,12)
            }
            if tab == 0, chat.isEmpty, !earlier.isEmpty {
                Plate(title:words("Use the ones from")) {
                    ForEach(earlier) { item in
                        PlateRow(title:item.title,detail:String(item.text.prefix(120)),action:{ withAnimation { chat = item.text }; TouchFeedback.shared.play(.confirm) })
                        if item.id != earlier.last?.id { PlateLine() }
                    }
                }
            }
        }
    }
}

// MARK: Cite

struct CiteSheet:View {
    let threads:[LocalThread], close:()->Void, pick:(LocalThread,[LocalTurn])->Void
    @State private var search = ""
    @State private var open:UUID?
    @State private var chosen = Set<UUID>()
    private var found:[LocalThread] {
        guard !search.isEmpty else { return Array(threads.prefix(60)) }
        return threads.filter { $0.title.localizedStandardContains(search) || $0.turns.contains { $0.content.localizedStandardContains(search) } }
    }
    var body:some View {
        SheetPage(title:L10n.string("Cite a conversation",table:.common),done:words("Cite"),ready:!chosen.isEmpty,commit:cite,close:close) {
            if threads.isEmpty {
                InkState(kind:.chats,title:words("Nothing to cite yet"),detail:words("Your other chats will show up here."))
            } else {
                SheetSearch(hint:words("Search your chats"),text:$search)
                if found.isEmpty { InkState(kind:.search,title:L10n.string("No results",table:.common)) }
                LazyVStack(spacing:10) {
                    ForEach(found,id:\.id) { thread in card(thread) }
                }
            }
        }
    }
    private func card(_ thread:LocalThread) -> some View {
        let opened = open == thread.id
        return VStack(alignment:.leading,spacing:0) {
            Button {
                withAnimation(.snappy(duration:0.34)) { open = opened ? nil : thread.id; chosen = [] }
                TouchFeedback.shared.play(opened ? .retract : .expand)
            } label:{
                HStack(alignment:.firstTextBaseline,spacing:12) {
                    VStack(alignment:.leading,spacing:4) {
                        Text(thread.title).font(.face(.body,.medium)).lineLimit(2).multilineTextAlignment(.leading)
                        if !opened { Text(thread.turns.last?.previewLine ?? "").font(.face(.footnote)).foregroundStyle(SheetKit.soft).lineLimit(1) }
                    }
                    Spacer(minLength:0)
                    Text(thread.updated,format:.dateTime.month(.abbreviated).day()).font(.face(.footnote)).foregroundStyle(SheetKit.soft)
                }
                .padding(16).contentShape(Rectangle())
            }
            .buttonStyle(PlatePress())
            if opened {
                ForEach(thread.turns.filter { !$0.excerpt.isEmpty && $0.failed != true }.suffix(40),id:\.id) { turn in
                    PlateLine()
                    Button {
                        if chosen.contains(turn.id) { chosen.remove(turn.id) } else if chosen.count < 6 { chosen.insert(turn.id) }
                        TouchFeedback.shared.play(.tab)
                    } label:{
                        HStack(alignment:.top,spacing:12) {
                            CheckMark(on:chosen.contains(turn.id)).padding(.top,1)
                            VStack(alignment:.leading,spacing:3) {
                                Text(turn.displayName).font(.face(.footnote,.medium)).foregroundStyle(SheetKit.soft)
                                Text(turn.excerpt.prefix(220)).font(.face(.subheadline)).lineLimit(3).multilineTextAlignment(.leading)
                            }
                            Spacer(minLength:0)
                        }
                        .padding(.horizontal,16).padding(.vertical,11).contentShape(Rectangle())
                    }
                    .buttonStyle(PlatePress()).accessibilityAddTraits(chosen.contains(turn.id) ? .isSelected : [])
                }
            }
        }
        .background(SheetKit.plate,in:RoundedRectangle(cornerRadius:SheetKit.corner,style:.continuous))
        .clipShape(RoundedRectangle(cornerRadius:SheetKit.corner,style:.continuous))
    }
    private func cite() {
        guard let thread = threads.first(where:{ $0.id == open }) else { return }
        TouchFeedback.shared.play(.confirm)
        pick(thread,thread.turns.filter { chosen.contains($0.id) })
    }
}

struct CheckMark:View {
    let on:Bool
    var body:some View {
        ZStack {
            Circle().strokeBorder(SheetKit.line,lineWidth:1.5)
            Circle().fill(SheetKit.tint).scaleEffect(on ? 1 : 0.2).opacity(on ? 1 : 0)
            if on { Mark(name:"check",size:13).foregroundStyle(SheetKit.onTint) }
        }
        .frame(width:22,height:22).animation(.snappy(duration:0.22),value:on)
    }
}

// MARK: Project

struct ProjectChoice:View {
    let current:String?, close:()->Void, pick:(String?)->Void
    @State private var search = ""
    @State private var problem = ""
    @State private var projects = ProjectDesk.shared.projects.filter { $0.archived != true }
    private var typed:String { search.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var found:[Project] { typed.isEmpty ? projects : projects.filter { $0.name.localizedStandardContains(typed) } }
    private var isNew:Bool { !typed.isEmpty && !projects.contains { $0.name.localizedCaseInsensitiveCompare(typed) == .orderedSame } }
    var body:some View {
        SheetPage(title:L10n.string("Add to project",table:.common),close:close) {
            SheetSearch(hint:words("Find or name a project"),text:$search)
            if isNew {
                Plate(note:problem.isEmpty ? nil : problem) {
                    PlateRow(icon:"plus",tint:SheetKit.tint,title:String(format:words("Create “%@”"),typed),action:create)
                }
            }
            if !found.isEmpty {
                Plate(note:words("Chats in a project can use each other’s memory.")) {
                    ForEach(found) { project in
                        HStack(spacing:0) {
                            ProjectBadge(project:project,side:32).padding(.leading,14)
                            PlateRow(title:project.name,detail:project.goal.split(separator:"\n").first.map(String.init) ?? "",action:{ pick(project.name) }) {
                                if project.name == current { Mark(name:"check",size:18).foregroundStyle(SheetKit.tint) }
                            }
                        }
                        if project.id != found.last?.id { PlateLine(inset:58) }
                    }
                }
            } else if !isNew {
                InkState(kind:.tasks,title:words("No projects yet"),detail:words("Type a name to make the first one."))
            }
            if current?.isEmpty == false {
                Plate { PlateRow(icon:"xmark",title:words("Take out of the project"),destructive:true,action:{ pick(nil) }) }
            }
        }
    }
    private func create() {
        do {
            let made = try ProjectDesk.shared.create(Project(name:typed),greeting:nil)
            pick(made.name)
        } catch { problem = NativeWorkspace.readableError(error) }
    }
}
struct ProjectBadge:View {
    let project:Project
    var side:CGFloat = 36
    var body:some View {
        Mark(name:project.icon,size:side * 0.52).foregroundStyle(Color(uiColor:project.color)).frame(width:side,height:side)
            .background(Color(uiColor:project.color).opacity(0.15),in:Circle()).accessibilityHidden(true)
    }
}

// MARK: Lock

struct LockSheet:View {
    let title:String, close:()->Void, lock:()->Void
    private var method:String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthentication,error:nil)
        return context.biometryType == .faceID ? "Face ID" : context.biometryType == .touchID ? "Touch ID" : words("your passcode")
    }
    @State private var shut = false
    var body:some View {
        VStack(spacing:0) {
            LockDrawing(shut:shut).frame(width:92,height:104).padding(.top,34)
            Text(words("Lock this chat")).font(Font(TideTheme.serif(26,.regular,.title2))).padding(.top,18).accessibilityAddTraits(.isHeader)
            Text(title).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).lineLimit(1).padding(.top,4).padding(.horizontal,28)
            VStack(alignment:.leading,spacing:12) {
                fact("eye",words("Its text and preview stay hidden in your chat list."))
                fact("magnifyingglass",words("Search, exports and other chats leave it out."))
                fact("clock",words("It closes itself when you leave the app."))
            }
            .padding(.top,22).padding(.horizontal,28)
            Spacer(minLength:16)
            Button {
                withAnimation(.spring(response:0.34,dampingFraction:0.62)) { shut = true }
                TouchFeedback.shared.play(.confirm)
                DispatchQueue.main.asyncAfter(deadline:.now() + 0.34,execute:lock)
            } label:{ Text(String(format:words("Lock with %@"),method)).font(.face(.body,.semibold)).foregroundStyle(SheetKit.onTint).frame(maxWidth:.infinity,minHeight:52) }
                .modifier(GlassShape(shape:Capsule(),tint:SheetKit.tint)).padding(.horizontal,20)
            Button(L10n.string("Cancel",table:.common),action:close).font(.face(.body)).foregroundStyle(SheetKit.ink).frame(minHeight:48).padding(.bottom,10)
        }
        .frame(maxWidth:.infinity).background(SheetKit.paper).foregroundStyle(SheetKit.ink)
    }
    private func fact(_ icon:String,_ text:String) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:12) {
            Mark(name:icon,size:17).foregroundStyle(SheetKit.soft).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            Text(text).font(.face(.subheadline)).frame(maxWidth:.infinity,alignment:.leading)
        }
    }
}
/// A padlock whose shackle drops when the chat is locked.
private struct LockDrawing:View {
    let shut:Bool
    var body:some View {
        ZStack {
            Path { p in
                p.move(to:CGPoint(x:26,y:52)); p.addLine(to:CGPoint(x:26,y:34))
                p.addCurve(to:CGPoint(x:66,y:34),control1:CGPoint(x:26,y:7),control2:CGPoint(x:66,y:7))
                p.addLine(to:CGPoint(x:66,y:shut ? 52 : 40))
            }
            .stroke(SheetKit.ink,style:StrokeStyle(lineWidth:3.2,lineCap:.round)).offset(y:shut ? 3 : -7)
            RoundedRectangle(cornerRadius:19,style:.continuous).fill(SheetKit.tint.opacity(0.22)).frame(width:70,height:54).offset(x:3,y:25)
            RoundedRectangle(cornerRadius:19,style:.continuous).stroke(SheetKit.ink,lineWidth:3.2).frame(width:70,height:54).offset(y:22)
            Capsule().fill(SheetKit.ink).frame(width:4.5,height:15).offset(y:22)
        }
        .accessibilityHidden(true)
    }
}

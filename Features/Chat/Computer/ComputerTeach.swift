import SwiftUI
import UIKit

/// Watches while the person shows how something is done on a computer, and writes down what they meant instead of where they
/// pressed: the name of a button, not its place. It only runs between their start and their stop.
@MainActor final class ComputerTeach:ObservableObject {
    struct Step:Identifiable,Equatable { let id = UUID(); var text:String }
    struct Part:Equatable { let role:String, name:String, app:String, frame:CGRect, focused:Bool }
    @Published var steps:[Step] = []
    let computer:String
    private let agent:DotAgent, whole:()->CGFloat
    private var parts:[Part] = [], reading:Task<Void,Never>?, line = "", told = Set<String>(), ended = false
    init(_ agent:DotAgent,computer:String,whole:@escaping ()->CGFloat) { self.agent = agent; self.computer = computer; self.whole = whole; read(0) }

    /// What there is to press is read ahead, because a press may take it away.
    private func read(_ wait:Double) {
        reading?.cancel()
        reading = Task { [weak self] in
            try? await Task.sleep(for:.seconds(wait)); guard !Task.isCancelled, let self else { return }
            guard let tree = try? await agent.call("ui.tree",["most":400],seconds:20), !Task.isCancelled else { return }
            parts = Self.read(tree)
        }
    }
    nonisolated static func read(_ tree:DotValue) -> [Part] {
        var app = ""
        return tree["parts"].items.compactMap { one in
            let role = one["role"].string, name = one["name"].string
            if role == "application" { app = name; return nil }
            let four = one["frame"].items.map(\.double); guard four.count == 4 else { return nil }
            return Part(role:role,name:name,app:app,frame:CGRect(x:four[0],y:four[1],width:four[2],height:four[3]),focused:one["is"].items.contains { $0.string == "focused" })
        }
    }
    /// The smallest thing with a name under a press. What an open menu offers lies above everything else.
    nonisolated static func under(_ at:CGPoint,_ parts:[Part]) -> Part? {
        let there = parts.filter { !$0.name.isEmpty && $0.frame.contains(at) && !["frame","window","application","terminal"].contains($0.role) }, menu = there.filter { $0.role.hasSuffix("menu item") }
        return (menu.isEmpty ? there : menu).min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }
    nonisolated static func hides(_ part:Part?) -> Bool { part.map { $0.role.contains("password") } ?? false }

    func pressed(_ at:CGPoint,_ button:ScreenButtons) {
        guard !ended else { return }
        close()
        // Programs that are drawn at twice the size tell their places in their own points.
        let share = max(1,whole()), part = Self.under(CGPoint(x:at.x / share,y:at.y / share),parts) ?? Self.under(at,parts), how = button == .right ? "Right-click" : "Click"
        if let part { add("\(how) “\(part.name)” (\(part.role))" + (part.app.isEmpty ? "" : " in \(part.app)")) } else { add("\(how) a place that has no name. Look at the screen to find it.") }
        read(0.7)
    }
    func typed(_ key:String) {
        guard !ended else { return }
        if key.count == 1, key != "\n" { line += key; return }
        if key == "backspace", !line.isEmpty { line.removeLast(); return }
        close(); add("Press \(key == "\n" ? "enter" : key)"); read(0.7)
    }
    func opened(_ program:String) { guard !ended, told.insert(program).inserted else { return }; close(); add("Open \(program)"); read(1.5) }
    /// What was written in one go. A password is never written down, and neither is anything that looks like one.
    private func close() {
        guard !line.isEmpty else { return }
        let text = line; line = ""
        let part = parts.first(where:\.focused)
        let field = part.map { $0.name.isEmpty ? "" : " into “\($0.name)”" } ?? ""
        if Self.hides(part) || ClipShelf.secret(text) || part == nil { add("Type what is needed\(field). It was not written down, ask the person for it.") } else { add("Type “\(text)”\(field)") }
    }
    private func add(_ text:String) { if steps.count < 120 { steps.append(Step(text:text)) } }
    func end() { close(); ended = true; reading?.cancel() }

    /// The skill as every Dot reads it.
    nonisolated static func body(name:String,use:String,steps:[String],notes:String,computer:String) -> String {
        func one(_ text:String) -> String { text.replacingOccurrences(of:"\n",with:" ").trimmingCharacters(in:.whitespaces) }
        let list = steps.map(one).filter { !$0.isEmpty }.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator:"\n")
        return "---\nname: \(one(name))\ndescription: \(one(use).isEmpty ? one(name) : one(use))\n---\n\nThe person showed this once on the computer “\(one(computer))”. It says what to do, not where: find each part by its name with ui_tree or by looking at the screen, because places and sizes change. Texts in quotes were an example; use what fits the present task. After every step make sure that it had its effect before the next. If something is missing or different, stop and say so instead of guessing. Ask before anything is sent, bought or deleted.\n\n## Steps\n\(list)" + (one(notes).isEmpty ? "" : "\n\n## Good to know\n\(notes.trimmingCharacters(in:.whitespacesAndNewlines))")
    }
}

/// The steps while they are written, or afterwards to put right.
struct TeachSheet:View {
    @ObservedObject var teach:ComputerTeach
    let done:(String?)->Void
    @State private var name = ""
    @State private var use = ""
    @State private var notes = ""
    @State private var fault = ""
    private func say(_ key:String) -> String { ComputerAgent.say(key) }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:22) {
                    Slab(note:fault.isEmpty ? say("Dots use it when a task fits this description.") : fault) {
                        TextField(say("Name of the skill"),text:$name).font(.face(.body)).padding(18).accessibilityIdentifier("teach.name")
                        PlateLine(inset:18)
                        TextField(say("When it is useful"),text:$use,axis:.vertical).font(.face(.body)).lineLimit(1...4).padding(18)
                    }
                    Slab(note:say("Change what is not right. Passwords were left out.")) {
                        if teach.steps.isEmpty { Text(say("Nothing was done.")).font(.face(.body)).foregroundStyle(SheetKit.soft).padding(18) }
                        ForEach($teach.steps) { $step in
                            if step.id != teach.steps.first?.id { PlateLine(inset:18) }
                            HStack(alignment:.center,spacing:8) {
                                TextField("",text:$step.text,axis:.vertical).font(.face(.body)).lineLimit(1...5).padding(.vertical,8)
                                Button { teach.steps.removeAll { $0.id == step.id } } label:{ Mark(name:"xmark",size:15).foregroundStyle(SheetKit.soft).frame(width:44,height:44) }.buttonStyle(.borderless).accessibilityLabel(L10n.string("Remove",table:.common))
                            }.padding(.leading,18).padding(.vertical,4)
                        }
                    }
                    Slab { TextField(say("Anything else a Dot should know"),text:$notes,axis:.vertical).font(.face(.body)).lineLimit(2...8).padding(18) }
                }.padding(20).frame(maxWidth:640).frame(maxWidth:.infinity)
            }
            .background(SheetKit.paper.ignoresSafeArea())
            .navigationTitle(say("What you showed")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button(L10n.string("Cancel",table:.common)) { done(nil) } }
                ToolbarItem(placement:.confirmationAction) { Button(say("Save as a skill")) { save() }.disabled(name.trimmingCharacters(in:.whitespaces).isEmpty || teach.steps.isEmpty).accessibilityIdentifier("teach.save") }
            }
        }
    }
    private func save() {
        let title = name.trimmingCharacters(in:.whitespaces)
        do { try DeviceSkills.add(title,body:ComputerTeach.body(name:title,use:use,steps:teach.steps.map(\.text),notes:notes,computer:teach.computer),symbol:"wand.and.stars"); done(title) } catch { fault = error.localizedDescription }
    }
}

extension ComputerPanel {
    /// Only where the computer can tell what its windows consist of.
    var teaches:Bool { session?.link is LinuxLink && session?.screen != nil && phase == .person }
    func teach() {
        if let now = teaching { stopTeaching(now); return }
        guard let session, let agent = (session.link as? LinuxLink)?.agent else { return }
        let made = ComputerTeach(agent,computer:ComputerBook.shared[session.id]?.name ?? "") { [weak self] in guard let self, seamed else { return 1 }; return CGFloat(field.whole) }
        teaching = made; helm.watched = { [weak self] in self?.teach() }
        hands.did = { [weak made] deed in switch deed { case .press(let at,let button): made?.pressed(at,button); case .key(let key): made?.typed(key) } }
        field.started = { [weak made] name in made?.opened(name) }
        news.show(say("Show it now. Open the panel again when you are done."),stays:false)
    }
    private func stopTeaching(_ now:ComputerTeach) {
        now.end(); teaching = nil; helm.watched = nil; hands.did = nil; field.started = nil
        guard var top = window?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        var sheet:UIViewController?
        let made = SheetKit.host(TeachSheet(teach:now) { [weak self] name in
            sheet?.dismiss(animated:true); sheet = nil
            if let name { self?.news.show(ComputerAgent.say("“%@” is saved. Dots can use it now.",name),stays:false) }
        })
        sheet = made; top.present(made,animated:true)
    }
}

import SwiftUI

func systemText(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.computer) : L10n.filled(key,table:.computer,values) }

/// What a settings page of the Linux on this device shows. Everything comes from `dot-agent` inside of it, and every
/// change goes there: first only to see what it would do, then for real.
@MainActor final class SystemStore:ObservableObject {
    struct Pending:Identifiable { let id = UUID(); let title:String, method:String, params:[String:DotValue], files:[DotValue], after:[String] }
    let id:UUID
    @Published private(set) var values:[String:DotValue] = [:]
    @Published var fault = ""
    /// The key of what is being done, and how far it is.
    @Published private(set) var busy = ""
    @Published private(set) var share:Double?
    @Published var pending:Pending?
    init(_ id:UUID) { self.id = id }
    subscript(_ method:String) -> DotValue { values[method] ?? .none }

    func agent() async throws -> DotAgent {
        guard let computer = ComputerBook.shared[id] else { throw ComputerFault.lost }
        let session:ComputerSession
        if let open = ComputerAgent.shared.session(id) { session = open } else { session = try await ComputerAgent.shared.connect(computer) }
        guard let agent = (session.link as? LinuxLink)?.agent else { throw AgentProblem(systemText("This Linux is from an older version. Set up a new one to get the desktop.")) }
        return agent
    }
    func load(_ methods:[String],_ params:DotValue = [:]) async {
        for method in methods {
            do { values[method] = try await agent().call(method,params,seconds:120) } catch is CancellationError { return } catch { fault = Self.words(error) }
        }
    }
    /// The agent says in English what is wrong, and that is more use than nothing.
    static func words(_ error:any Error) -> String { (error as? AgentProblem).map { $0.localizedDescription } ?? ComputerText.fault(error) }

    /// Shows what a change would do to the files, and waits for a yes.
    func propose(_ title:String,_ method:String,_ params:[String:DotValue],after:[String]) {
        guard busy.isEmpty else { return }
        busy = method; fault = ""; pending = nil
        Task {
            defer { busy = "" }
            do {
                let seen = try await agent().call(method,.object(params.merging(["preview":true]) { $1 }),seconds:60)["preview"].items
                if seen.isEmpty { return }
                withAnimation(.snappy(duration:0.25)) { pending = Pending(title:title,method:method,params:params,files:seen,after:after) }
            } catch { fault = Self.words(error) }
        }
    }
    func apply() {
        guard let now = pending else { return }
        withAnimation(.snappy(duration:0.2)) { pending = nil }
        act(now.method,now.method,now.params,after:now.after)
    }
    func act(_ key:String,_ method:String,_ params:[String:DotValue] = [:],after:[String],done:@escaping @MainActor (DotValue)->Void = { _ in }) {
        guard busy.isEmpty else { return }
        busy = key; fault = ""; share = nil
        Task {
            do {
                let answer = try await agent().call(method,.object(params),seconds:1800) { line in if let part = LinuxDesktop.share(line) { Task { @MainActor in self.share = part } } }
                TouchFeedback.shared.play(.completion)
                done(answer)
                await load(after)
            } catch is CancellationError {} catch { fault = Self.words(error) }
            busy = ""; share = nil
        }
    }
    /// The Linux goes to sleep by itself some time after the last page is left.
    func leave() { ComputerAgent.shared.settle() }
}

/// The frame every page of the system has: what went wrong, what is about to change, and then the page.
struct SystemFrame<Page:View>:View {
    @ObservedObject var store:SystemStore
    let first:[String]
    @ViewBuilder let page:Page
    @State private var ready = false
    var body:some View {
        VStack(alignment:.leading,spacing:22) {
            if !store.fault.isEmpty {
                Slab { PlateRow(icon:"exclamationmark.triangle",title:store.fault) { Button { store.fault = "" } label:{ Mark(name:"xmark",size:15).foregroundStyle(SheetKit.soft).frame(width:44,height:44) }.buttonStyle(.borderless).accessibilityLabel(L10n.string("Close",table:.common)) } }
            }
            if let pending = store.pending { SystemChange(pending:pending,yes:store.apply,no:{ withAnimation(.snappy(duration:0.2)) { store.pending = nil } }) }
            if ready { page } else if store.fault.isEmpty { ProgressView().frame(maxWidth:.infinity).padding(40) }
        }
        .task { if !ready { await store.load(first); ready = first.allSatisfy { !store[$0].isNone } } }
        .onDisappear { store.leave() }
    }
}

/// The lines that go and the lines that come, file by file.
private struct SystemChange:View {
    let pending:SystemStore.Pending, yes:()->Void, no:()->Void
    private struct Line:Identifiable { let id:Int; let gone:Bool, text:String }
    private static func lines(_ file:DotValue) -> [Line] {
        let old = file["before"].string.components(separatedBy:"\n"), new = file["after"].string.components(separatedBy:"\n")
        let all = new.difference(from:old).map { step -> (Bool,String) in switch step { case .remove(_,let text,_): (true,text); case .insert(_,let text,_): (false,text) } }
        return all.filter { !$0.1.isEmpty }.prefix(24).enumerated().map { Line(id:$0.offset,gone:$0.element.0,text:$0.element.1) }
    }
    var body:some View {
        Slab(note:systemText("If it does not work afterwards, everything goes back by itself.")) {
            PlateRow(icon:"doc.text.magnifyingglass",title:pending.title,detail:systemText("This is what changes"))
            ForEach(Array(pending.files.enumerated()),id:\.offset) { _,file in
                PlateLine(inset:18)
                VStack(alignment:.leading,spacing:5) {
                    Text(file["path"].string).font(.system(.caption,design:.monospaced)).foregroundStyle(SheetKit.soft)
                    ForEach(Self.lines(file)) { line in
                        HStack(alignment:.firstTextBaseline,spacing:8) {
                            Text(verbatim:line.gone ? "−" : "+").foregroundStyle(line.gone ? Color.red : SheetKit.tint)
                            Text(verbatim:line.text).strikethrough(line.gone,color:SheetKit.soft).foregroundStyle(line.gone ? SheetKit.soft : SheetKit.ink)
                        }.font(.system(.footnote,design:.monospaced))
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,18).padding(.vertical,12).environment(\.layoutDirection,.leftToRight)
            }
            PlateLine(inset:18)
            HStack(spacing:10) {
                Button(action:no) { Text(L10n.string("Cancel",table:.common)).font(.face(.body)).frame(maxWidth:.infinity,minHeight:46) }.buttonStyle(.plain).modifier(GlassShape(shape:Capsule()))
                Button(action:yes) { Text(systemText("Apply")).font(.face(.body)).foregroundStyle(SheetKit.onTint).frame(maxWidth:.infinity,minHeight:46) }.buttonStyle(.plain).modifier(GlassShape(shape:Capsule(),tint:SheetKit.tint))
            }.padding(14)
        }
    }
}
/// One value that is typed in and sent when it is finished.
struct SystemField:View {
    let title:String, old:String, hint:String, save:(String)->Void
    @State private var text = ""
    @FocusState private var on:Bool
    init(_ title:String,_ old:String,hint:String = "",save:@escaping (String)->Void) { self.title = title; self.old = old; self.hint = hint; self.save = save; _text = State(initialValue:old) }
    var body:some View {
        HStack(spacing:12) {
            Text(title).font(.face(.body)).layoutPriority(1)
            TextField(hint,text:$text).font(.face(.body)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.trailing).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.done).focused($on)
                .onSubmit { if text != old { save(text.trimmingCharacters(in:.whitespaces)) } }
            if on, text != old { Button { on = false; save(text.trimmingCharacters(in:.whitespaces)) } label:{ Mark(name:"checkmark",size:17).foregroundStyle(SheetKit.tint).frame(width:32,height:44) }.buttonStyle(.borderless).accessibilityLabel(systemText("Apply")) }
        }.padding(.horizontal,18).frame(minHeight:54).onChange(of:old) { _,now in if !on { text = now } }
    }
}

import SwiftUI

/// What Dot keeps in mind, written as a page. Every line can be changed where it stands. New ones are written at the foot.
struct MemorySheet:View {
    struct Note:Identifiable,Equatable { let id = UUID(); var text:String }
    @State private var tab = 0
    @State private var chat:[Note]
    @State private var everywhere:[Note]
    @State private var uses:Bool
    @State private var fresh = ""
    @State private var offers:[Note] = []
    @State private var looking = false
    @State private var nothing = false
    let said:[String], solo:Bool, close:()->Void, save:(String,String,Bool)->Void
    @FocusState private var typing:Bool
    @FocusState private var editing:UUID?
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var still

    init(chat:String?,everywhere:String,uses:Bool,said:[String],close:@escaping ()->Void,save:@escaping (String,String,Bool)->Void) {
        func notes(_ text:String) -> [Note] { text.split(separator:"\n").map { Note(text:$0.trimmingCharacters(in:.whitespaces)) }.filter { !$0.text.isEmpty } }
        _chat = State(initialValue:notes(chat ?? "")); _tab = State(initialValue:chat == nil ? 1 : 0); _everywhere = State(initialValue:notes(everywhere)); _uses = State(initialValue:uses)
        self.said = said; self.solo = chat == nil; self.close = close; self.save = save
    }
    private var notes:Binding<[Note]> { tab == 0 ? $chat : $everywhere }
    private var motion:Animation { still ? .easeOut(duration:0.15) : .spring(response:0.42,dampingFraction:0.82) }

    var body:some View {
        SheetPage(title:L10n.string("Memory",table:.common),close:close) {
            if !solo { TabsRow(titles:[words("This chat"),words("Every chat")],index:$tab) }
            VStack(alignment:.leading,spacing:20) {
                if notes.wrappedValue.isEmpty, !(tab == 0 && !offers.isEmpty) {
                    Text(words(tab == 0 ? "Nothing to keep in mind for this chat yet." : "Dot does not know anything about you yet.")).font(Font(TideTheme.serif(24,.regular,.title2))).foregroundStyle(SheetKit.soft).padding(.vertical,18)
                }
                ForEach(notes) { $note in line($note) }
                if tab == 0 { ForEach(offers) { offer($0) } }
                if tab == 0, !said.isEmpty { suggest }
            }.padding(.horizontal,4).frame(maxWidth:.infinity,alignment:.leading).opacity(uses ? 1 : 0.42).animation(.easeOut(duration:0.2),value:uses)
            Plate(note:words("Dot reads these before it answers. Nothing is added unless you add it.")) {
                PlateRow(title:words("Use memory in replies")) { Toggle("",isOn:$uses).labelsHidden().accessibilityLabel(words("Use memory in replies")) }
            }.padding(.top,14)
        }
        .safeAreaInset(edge:.bottom,spacing:0) { composer }
        .onChange(of:uses) { store() }
        .onChange(of:chat) { store() }
        .onChange(of:everywhere) { store() }
        .onChange(of:tab) { editing = nil; nothing = false }
        .onChange(of:editing) { old,_ in if let old { withAnimation(motion) { notes.wrappedValue.removeAll { $0.id == old && $0.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty } } } }
    }
    private func line(_ note:Binding<Note>) -> some View {
        let id = note.wrappedValue.id, on = editing == id
        return HStack(alignment:.firstTextBaseline,spacing:6) {
            TextField("",text:note.text,axis:.vertical).font(Font(TideTheme.serif(21,.regular,.title3))).lineSpacing(3).focused($editing,equals:id).submitLabel(.done)
                .onChange(of:note.wrappedValue.text) { _,new in if new.contains("\n") { note.wrappedValue.text = new.replacing("\n",with:""); editing = nil } }
            Button { withAnimation(motion) { notes.wrappedValue.removeAll { $0.id == id } }; TouchFeedback.shared.play(.delete) } label:{ Mark(name:"xmark",size:13).foregroundStyle(SheetKit.soft.opacity(on ? 1 : 0.55)).frame(width:44,height:36).contentShape(Rectangle()) }
                .buttonStyle(.plain).accessibilityLabel(L10n.string("Remove",table:.common) + " " + note.wrappedValue.text)
        }.matchedGeometryEffect(id:id,in:space,properties:.position).transition(.asymmetric(insertion:.offset(y:still ? 0 : 60).combined(with:.opacity),removal:.opacity))
    }
    /// Not kept yet, so it stands there pale. A touch makes it ink.
    private func offer(_ note:Note) -> some View {
        Button { withAnimation(motion) { offers.removeAll { $0.id == note.id }; chat.append(note) }; TouchFeedback.shared.play(.confirm) } label:{
            HStack(alignment:.firstTextBaseline,spacing:6) {
                Text(note.text).font(Font(TideTheme.serif(21,.regular,.title3))).lineSpacing(3).foregroundStyle(SheetKit.soft).multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading)
                Mark(name:"plus",size:17).foregroundStyle(SheetKit.tint).frame(width:44,height:36)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).matchedGeometryEffect(id:note.id,in:space,properties:.position).transition(.opacity).accessibilityHint(L10n.string("Add",table:.common))
    }
    @ViewBuilder private var suggest:some View {
        if !offers.isEmpty { Text(words("Found on this device. Keep the ones that are true.")).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }
        else {
            Button(action:look) {
                HStack(spacing:9) { if looking { ProgressView().controlSize(.small) } else { Mark(name:"spark",size:17) }; Text(words(nothing ? "Nothing new in what you said" : "Suggest from what I said")).font(.face(.callout,.medium)) }.foregroundStyle(nothing ? SheetKit.soft : SheetKit.tint).frame(minHeight:44)
            }.buttonStyle(.plain).disabled(looking || nothing)
        }
    }
    private var composer:some View {
        HStack(alignment:.bottom,spacing:6) {
            TextField(words(tab == 0 ? "Something to remember in this chat" : "Something to remember about you"),text:$fresh,axis:.vertical).font(.face(.body)).lineLimit(1...5).focused($typing).submitLabel(.done)
                .onChange(of:fresh) { _,new in if new.hasSuffix("\n") { fresh = String(new.dropLast()); add() } }.padding(.vertical,13)
            Button(action:add) { Mark(name:"arrow.up",size:18).foregroundStyle(blank ? SheetKit.soft : SheetKit.onTint).frame(width:38,height:38).background(blank ? SheetKit.ink.opacity(0.07) : SheetKit.tint,in:Circle()) }
                .buttonStyle(.plain).disabled(blank).padding(.vertical,6).accessibilityLabel(L10n.string("Add",table:.common)).animation(.easeOut(duration:0.15),value:blank)
        }
        .padding(.leading,20).padding(.trailing,6).foregroundStyle(SheetKit.ink).modifier(GlassShape(shape:RoundedRectangle(cornerRadius:25,style:.continuous))).padding(.horizontal,16).padding(.top,8).padding(.bottom,10)
    }
    private var blank:Bool { fresh.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    private func add() {
        guard !blank else { return }
        withAnimation(motion) { notes.wrappedValue.append(Note(text:fresh.trimmingCharacters(in:.whitespacesAndNewlines).replacing("\n",with:" "))) }
        fresh = ""; typing = true; TouchFeedback.shared.play(.confirm)
    }
    private func store() {
        func line(_ notes:[Note]) -> String { notes.map { $0.text.trimmingCharacters(in:.whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator:"\n") }
        save(line(chat),line(everywhere),uses)
    }
    /// The person's own words, never the assistant's, are the only thing worth keeping.
    private func look() {
        looking = true
        Task {
            let known = Set(chat.map(\.text)), found = await PersonalFacts.stated(in:said).filter { !known.contains($0) }
            withAnimation(motion) { offers = found.prefix(5).map { Note(text:$0) }; looking = false; nothing = found.isEmpty }
            if found.isEmpty { UIAccessibility.post(notification:.announcement,argument:words("Nothing new in what you said")); TouchFeedback.shared.play(.cancel) }
        }
    }
}

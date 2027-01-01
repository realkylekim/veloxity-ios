import SwiftUI
import UIKit

/// The prompt library: find one, fill in its blanks, and it goes into the message box. Nothing is sent from here.
struct PromptsPage:View {
    enum Place:Hashable { case prompt(PromptBook.Prompt), write(PromptBook.Prompt?) }
    let use:(String)->Void
    let close:()->Void
    @State private var shelf = PromptShelf()
    @State private var path:[Place] = []
    @State private var query = ""
    @State private var group:String?
    private func say(_ key:String) -> String { L10n.string(key,table:.common) }

    var body:some View {
        NavigationStack(path:$path) {
            SheetPage(title:say("Prompts"),close:close) {
                HStack(spacing:12) {
                    SheetSearch(hint:say("Search prompts"),text:$query)
                    RoundGlass("plus",label:say("Write your own"),filled:true) { path.append(.write(nil)) }
                        .accessibilityIdentifier("prompt-new")
                }
                if query.isEmpty { groups }
                let sections = shelf.sections(query,group)
                if sections.isEmpty { empty }
                LazyVStack(alignment:.leading,spacing:22) {
                    ForEach(sections,id:\.id) { section in
                        Plate(title:section.name.isEmpty || group != nil ? nil : section.name) {
                            ForEach(section.prompts) { prompt in
                                if prompt.id != section.prompts.first?.id { PlateLine() }
                                row(prompt)
                            }
                        }
                    }
                }
            }
            .toolbarVisibility(.hidden,for:.navigationBar)
            .navigationDestination(for:Place.self) { place in
                Group { switch place {
                case .prompt(let prompt): PromptForm(prompt:prompt,shelf:shelf,edit:{ path.append(.write(prompt)) },back:{ path.removeLast() }) { use($0) }
                case .write(let old): PromptWriter(old:old,shelf:shelf,back:{ path.removeLast() }) {
                    query = ""; group = PromptBook.mine; path.removeAll()
                }
                } }.toolbarVisibility(.hidden,for:.navigationBar)
            }
        }
        .tint(SheetKit.tint)
    }

    /// Plain words that turn dark when chosen. The row runs to the edges of the sheet.
    private var groups:some View {
        ScrollView(.horizontal) {
            HStack(spacing:8) {
                chip(nil,say("All"))
                chip("favorites",say("Favorites"))
                if !shelf.own.isEmpty { chip(PromptBook.mine,say("Your prompts")) }
                ForEach(PromptBook.shared.groups) { chip($0.id,$0.name) }
            }.padding(.horizontal,20)
        }
        .scrollIndicators(.hidden).padding(.horizontal,-20)
    }
    private func chip(_ id:String?,_ name:String) -> some View {
        let chosen = group == id
        return Button { TouchFeedback.shared.play(.detent); withAnimation(.snappy(duration:0.24)) { group = id } } label:{
            Text(name).font(.face(.subheadline)).foregroundStyle(chosen ? SheetKit.paper : SheetKit.ink)
                .padding(.horizontal,15).frame(minHeight:38)
                .background(chosen ? SheetKit.ink : SheetKit.plate,in:Capsule()).padding(.vertical,3).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
    }
    private func row(_ prompt:PromptBook.Prompt) -> some View {
        let kept = shelf.favorites.contains(prompt.id)
        return HStack(spacing:0) {
            Button { TouchFeedback.shared.play(.expand); path.append(.prompt(prompt)) } label:{
                VStack(alignment:.leading,spacing:3) {
                    Text(prompt.name).font(.face(.body)).foregroundStyle(SheetKit.ink)
                    Text(prompt.words.replacingOccurrences(of:"\n",with:" ")).font(.face(.footnote)).foregroundStyle(SheetKit.soft).lineLimit(2)
                }
                .multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading)
                .padding(.leading,16).padding(.vertical,13).contentShape(Rectangle())
            }
            .buttonStyle(PlatePress()).accessibilityIdentifier("prompt-" + prompt.id)
            Button { TouchFeedback.shared.play(.confirm); withAnimation(.snappy(duration:0.2)) { shelf.star(prompt) } } label:{
                Mark(name:"bookmark",size:19).foregroundStyle(kept ? SheetKit.tint : SheetKit.soft.opacity(0.55)).frame(width:52).frame(minHeight:54).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(say("Favorites") + ", " + prompt.name).accessibilityAddTraits(kept ? .isSelected : [])
        }
    }
    private var empty:some View {
        Text(query.isEmpty ? say("Mark a prompt with the bookmark and it stays here.") : say("No prompt matches. Try another word."))
            .font(.face(.body)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.center).frame(maxWidth:.infinity).padding(.vertical,56)
    }
}

/// One prompt with its blanks. The text above follows what is typed below.
private struct PromptForm:View {
    let prompt:PromptBook.Prompt
    let shelf:PromptShelf
    let edit:()->Void
    let back:()->Void
    let use:(String)->Void
    @State private var values:[Int:String] = [:]
    @FocusState private var focus:Int?
    private func say(_ key:String) -> String { L10n.string(key,table:.common) }
    private var pieces:[PromptBook.Piece] { PromptBook.pieces(prompt.words) }
    private var blanks:[(index:Int,name:String)] { pieces.compactMap { if case .blank(let index,let name) = $0 { (index,name) } else { nil } } }

    var body:some View {
        InnerPage(title:prompt.name,back:back) {
            Text(shown).font(Font(UIFont.reply())).lineSpacing(5).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,4)
                .animation(.snappy(duration:0.2),value:focus)
            if !blanks.isEmpty {
                Plate(note:say("You can leave one empty and fill it in later.")) {
                    ForEach(blanks,id:\.index) { blank in
                        if blank.index > 0 { PlateLine() }
                        VStack(alignment:.leading,spacing:4) {
                            Text(blank.name.prefix(1).uppercased() + blank.name.dropFirst()).font(.face(.footnote)).foregroundStyle(focus == blank.index ? SheetKit.tint : SheetKit.soft)
                            TextField("",text:Binding(get:{ values[blank.index] ?? "" },set:{ values[blank.index] = String($0.prefix(20_000)) }),axis:.vertical)
                                .font(.face(.body)).lineLimit(1...8).focused($focus,equals:blank.index).accessibilityLabel(blank.name)
                        }
                        .padding(.horizontal,16).padding(.vertical,11).contentShape(Rectangle()).onTapGesture { focus = blank.index }
                    }
                }
            }
            if prompt.borrowed { Text(say("This prompt is written in English. The answer comes in your language.")).font(.face(.footnote)).foregroundStyle(SheetKit.soft).padding(.horizontal,16) }
            Plate {
                PlateRow(icon:"square.and.pencil",title:say(prompt.group == PromptBook.mine ? "Edit" : "Write your own"),action:edit)
                if prompt.group == PromptBook.mine {
                    PlateLine(inset:54)
                    PlateRow(icon:"trash",title:say("Delete"),destructive:true,action:{ back(); shelf.remove(prompt) })
                }
            }
        }
        .safeAreaInset(edge:.bottom) {
            Button { TouchFeedback.shared.play(.confirm); use(PromptBook.fill(prompt.words,values)) } label:{
                Text(say("Put in message box")).font(.face(.headline)).foregroundStyle(SheetKit.onTint).frame(maxWidth:.infinity,minHeight:52)
            }
            .buttonStyle(.plain).modifier(GlassShape(shape:Capsule(),tint:SheetKit.tint)).padding(.horizontal,20).padding(.bottom,8)
            .accessibilityIdentifier("prompt-use")
        }
    }
    private var shown:AttributedString {
        pieces.reduce(into:AttributedString()) { all,piece in
            switch piece {
            case .words(let words): all += AttributedString(words)
            case .blank(let index,let name):
                let value = (values[index] ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                var part = AttributedString(value.isEmpty ? name : value)
                part.foregroundColor = SheetKit.tint
                if focus == index { part.underlineStyle = .single }
                all += part
            }
        }
    }
}

private struct PromptWriter:View {
    let old:PromptBook.Prompt?
    let shelf:PromptShelf
    let back:()->Void
    let done:()->Void
    @State private var name:String
    @State private var words:String
    init(old:PromptBook.Prompt?,shelf:PromptShelf,back:@escaping ()->Void,done:@escaping ()->Void) {
        self.old = old; self.shelf = shelf; self.back = back; self.done = done
        _name = State(initialValue:old?.name ?? ""); _words = State(initialValue:old?.words ?? "")
    }
    private func say(_ key:String) -> String { L10n.string(key,table:.common) }
    private var ready:Bool { ![name,words].contains { $0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty } }
    var body:some View {
        InnerPage(title:say(old?.group == PromptBook.mine ? "Edit" : "Write your own"),back:back) {
            Plate { TextField(say("Name"),text:$name).font(.face(.body)).padding(16).frame(minHeight:54).onChange(of:name) { _,new in if new.count > 80 { name = String(new.prefix(80)) } } }
            Plate(note:say("Put a word in [brackets] where something changes each time. It becomes a blank to fill in.")) { SheetEditor(hint:say("Prompt"),text:$words,least:180,limit:8000) }
        }
        .safeAreaInset(edge:.bottom) {
            Button { TouchFeedback.shared.play(.confirm); shelf.write(name.trimmingCharacters(in:.whitespacesAndNewlines),words,over:old); done() } label:{
                Text(say("Save prompt")).font(.face(.headline)).foregroundStyle(SheetKit.onTint).frame(maxWidth:.infinity,minHeight:52)
            }
            .buttonStyle(.plain).modifier(GlassShape(shape:Capsule(),tint:SheetKit.tint)).disabled(!ready).opacity(ready ? 1 : 0.45).padding(.horizontal,20).padding(.bottom,8)
        }
    }
}

extension UIViewController {
    /// Shows the prompts over this page. `use` gets the finished text once the sheet is gone.
    func showPrompts(_ use:@escaping (String)->Void) {
        guard presentedViewController == nil else { return }
        view.endEditing(true)
        present(SheetKit.host(PromptsPage(use:{ [weak self] text in self?.dismiss(animated:true) { use(text) } },close:{ [weak self] in self?.dismiss(animated:true) }).typed()),animated:true)
    }
}
extension GlassInput {
    /// Puts a prompt after what is already typed and selects its first blank.
    func place(_ prompt:String) {
        let draft = (textView.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        textView.text = draft.isEmpty ? prompt : draft + "\n\n" + prompt
        textView.delegate?.textViewDidChange?(textView)
        textView.becomeFirstResponder()
        let all = textView.text as NSString
        let blank = all.range(of:#"\[[^\[\]\n]{1,80}\]"#,options:.regularExpression)
        textView.selectedRange = blank.location == NSNotFound ? NSRange(location:all.length,length:0) : blank
    }
}

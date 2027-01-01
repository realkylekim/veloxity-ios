import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Choosing a file for a program: the folders of the computer as a list for a finger, and the files of this device behind one
/// button. The program's own window for it stays open, and gets the answer.
struct NativeChooser:View {
    @ObservedObject var state:NativeState
    let id:String
    @State private var folder = ""
    @State private var files:[ComputerFile] = []
    @State private var name = ""
    @State private var chosen:String?
    @State private var waiting = false
    @State private var problem = ""
    @State private var importing = false
    @FocusState private var writing:Bool

    private var link:(any ComputerLink)? { state.session?.link }
    /// Only a window for saving asks for a name.
    private var saves:Bool { state.program.tree.subtree(id).contains { $0.kind == .entry && !$0.hidden && !state.inBar($0.id) } }
    /// What the program wants to know besides the file, such as the encoding.
    private var extras:[(label:String?,field:String)] {
        let labels = Dictionary(state.plan.forms.flatMap(\.rows).map { ($0.field,$0.label) },uniquingKeysWith:{ a,_ in a })
        return state.program.tree.visible.filter { ($0.kind == .combo && $0.opts.count > 1 || $0.kind == .check) && !state.inBar($0.id) }.map { (labels[$0.id].flatMap { $0 }.flatMap { state[$0]?.text },$0.id) }
    }
    private var answer:NativePlan.Action? { state.plan.actions.first(where:\.isDefault) ?? state.plan.actions.last { !$0.cancel } }
    private var cancel:NativePlan.Action? { state.plan.actions.first(where:\.cancel) }

    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:4) {
                Button { TouchFeedback.shared.play(.detent); go((folder as NSString).deletingLastPathComponent) } label:{ Mark(name:"chevron.backward",size:20).frame(width:44,height:44).contentShape(Rectangle()) }.disabled(folder == "/" || folder.isEmpty).accessibilityLabel(ComputerAgent.say("Folder above"))
                VStack(alignment:.leading,spacing:1) { Text((folder as NSString).lastPathComponent).font(.face(.headline)).lineLimit(1); Text(folder).font(.face(.caption)).foregroundStyle(SheetKit.soft).lineLimit(1).truncationMode(.head) }
                Spacer(minLength:8)
                Button { if saves { Task { await deliver() } } else { importing = true } } label:{ Text(ComputerAgent.say(saves ? "Save to Files" : "From Files")).font(.face(.subheadline)).padding(.horizontal,14).frame(minHeight:40).background(SheetKit.ink.opacity(0.08),in:Capsule()) }.buttonStyle(KitPressing()).disabled(waiting || saves && name.isEmpty)
            }.padding(.horizontal,8).padding(.vertical,6)
            if saves { TextField(ComputerAgent.say("Name of the file"),text:$name).font(.face(.body)).autocorrectionDisabled().textInputAutocapitalization(.never).padding(.horizontal,16).frame(minHeight:48).modifier(KitWell(focus:writing,round:24)).focused($writing).padding(.horizontal,16).padding(.bottom,8) }
            if !problem.isEmpty { Text(problem).font(.face(.footnote)).foregroundStyle(.red).padding(.horizontal,16).frame(maxWidth:.infinity,alignment:.leading) }
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(files.filter { !$0.name.hasPrefix(".") },id:\.name) { file in
                        let path = (folder as NSString).appendingPathComponent(file.name)
                        Button { TouchFeedback.shared.play(.traitTick); if file.kind == .folder { go(path) } else { chosen = path; name = file.name } } label:{
                            HStack(spacing:14) {
                                Image(uiImage:FileArt.image(GuestItem(name:file.name,path:path,kind:file.kind == .folder ? .folder : file.kind == .link ? .link : .file),34)).accessibilityHidden(true)
                                Text(file.name).font(.face(.body)).lineLimit(1).truncationMode(.middle).frame(maxWidth:.infinity,alignment:.leading)
                                if chosen == path { Mark(name:"checkmark",size:18).foregroundStyle(SheetKit.tint) } else if file.kind != .folder { Text(FileTools.size(file.size)).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }
                            }.padding(.horizontal,18).frame(minHeight:52).contentShape(Rectangle())
                        }.buttonStyle(PlatePress()).accessibilityAddTraits(chosen == path ? .isSelected : [])
                    }
                }
            }
            if !extras.isEmpty { VStack(spacing:0) { ForEach(extras,id:\.field) { NativeControl(state,$0.field,label:$0.label).padding(.horizontal,16).padding(.vertical,9) } }.background(SheetKit.ink.opacity(0.05),in:RoundedRectangle(cornerRadius:SheetKit.corner,style:.continuous)).padding(.horizontal,16).padding(.top,8) }
            HStack(spacing:10) {
                if let cancel { NativeAct(state:state,act:cancel,wide:true) }
                if let answer { Button { give(saves ? (folder as NSString).appendingPathComponent(name) : chosen ?? folder) } label:{ Text(state[answer.id]?.name ?? "").font(.face(.headline)).frame(maxWidth:.infinity,minHeight:50).foregroundStyle(SheetKit.onTint).background(SheetKit.tint,in:Capsule()) }.buttonStyle(KitPressing()).disabled(waiting || (saves ? name.isEmpty : chosen == nil)).opacity(waiting || (saves ? name.isEmpty : chosen == nil) ? 0.4 : 1) }
            }.padding(16)
        }
        .overlay(alignment:.top) { if waiting { KitProgress(share:nil).padding(.horizontal,16) } }
        .task {
            let now = state[id]?.v.string ?? ""
            if saves { name = (now as NSString).lastPathComponent }
            go(now.hasPrefix("/") ? (now as NSString).deletingLastPathComponent : (try? await link?.run("pwd",input:nil,seconds:10) { _,_ in })?.text.trimmingCharacters(in:.whitespacesAndNewlines) ?? "/")
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.item]) { result in if case .success(let url) = result { Task { await bring(url) } } }
    }
    private func go(_ path:String) {
        folder = path.isEmpty ? "/" : path; if !saves { chosen = nil }
        Task { do { let all = try await link?.list(folder) ?? []; problem = ""; if folder == path || path.isEmpty {
            // Folders first, and names the way people sort them.
            files = all.sorted { ($0.kind == .folder) != ($1.kind == .folder) ? $0.kind == .folder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } } catch { problem = error.localizedDescription } }
    }
    /// The program is told which file, and then the same button is pressed there.
    private func give(_ path:String) {
        guard let answer else { return }
        waiting = true; problem = ""
        Task {
            var failed = ""
            state.link?.tell(["do":"value","id":.text(id),"v":.text(path)]) { if case .failure(let error) = $0 { failed = error.localizedDescription } }
            try? await Task.sleep(for:.milliseconds(350)); waiting = false
            guard failed.isEmpty else { problem = failed; return }
            TouchFeedback.shared.play(.confirm); state.program.press(answer.id)
        }
    }
    private func bring(_ url:URL) async {
        let open = url.startAccessingSecurityScopedResource(); defer { if open { url.stopAccessingSecurityScopedResource() } }
        waiting = true; defer { waiting = false }
        do {
            guard let link else { return }
            var path = (folder as NSString).appendingPathComponent(url.lastPathComponent)
            // Nothing that is there already is written over.
            let stem = (url.lastPathComponent as NSString).deletingPathExtension, ending = url.pathExtension
            for n in 2..<100 { if try await link.look(path) == nil { break }; path = (folder as NSString).appendingPathComponent("\(stem) \(n)" + (ending.isEmpty ? "" : "." + ending)) }
            try await link.send(url,to:path) { _ in true }
            give(path)
        } catch { problem = error.localizedDescription }
    }
    private func deliver() async {
        guard let link, !name.isEmpty else { return }
        let path = (folder as NSString).appendingPathComponent(name), before = try? await link.look(path)
        if before != nil { problem = ComputerAgent.say("There is already a file with this name."); return }
        let session = state.session
        give(path)
        for _ in 0..<40 {
            try? await Task.sleep(for:.milliseconds(250))
            guard let there = try? await session?.link.look(path), there.size >= 0 else { continue }
            let file = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString,directoryHint:.isDirectory); try? FileManager.default.createDirectory(at:file,withIntermediateDirectories:true)
            let copy = file.appending(path:name)
            do { try await session?.link.fetch(path,to:copy,most:.max) { _ in true } } catch { return }
            // The window of the program is gone by now, so the picker belongs to the app.
            NativeMount.top()?.present(UIDocumentPickerViewController(forExporting:[copy],asCopy:true),animated:true); return
        }
    }
}

/// A button for a file in a form.
struct NativeFileRow:View {
    let state:NativeState, id:String, title:String, path:String
    var body:some View {
        Button { state.program.press(id) } label:{ HStack { Text(title).font(.face(.body)).foregroundStyle(SheetKit.ink); Spacer(minLength:8); Text((path as NSString).lastPathComponent).font(.face(.body)).lineLimit(1).foregroundStyle(SheetKit.soft); Mark(name:"folder",size:18).foregroundStyle(SheetKit.tint) }.frame(minHeight:30).contentShape(Rectangle()) }.buttonStyle(.plain)
    }
}

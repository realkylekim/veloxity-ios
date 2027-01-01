import Combine
import SwiftUI
import UIKit

/// What a file manager shows and does. It reads the files of the computer itself, so places that are no folders work as well,
/// and it takes the program's own window along wherever it goes.
@MainActor final class FilesModel:ObservableObject {
    enum View:String,CaseIterable { case grid, list, columns, gallery }
    struct Change:Equatable { var paths:[String], cut:Bool }
    let state:NativeState, session:ComputerSession, files:GuestFiles
    @Published private(set) var place = GuestPlace.folder("/")
    @Published private(set) var items:[GuestItem] = []
    @Published private(set) var problem:GuestProblem?
    @Published private(set) var loading = false
    @Published var chosen:Set<String> = []
    @Published var picking = false
    @Published var words = "" { didSet { if words != oldValue { look() } } }
    @Published private(set) var searching = false
    @Published var view:View { didSet { UserDefaults.standard.set(view.rawValue,forKey:"computer.files.view") } }
    @Published var sort = GuestItem.Sort.name { didSet { order() } }
    @Published var rising = true { didSet { order() } }
    @Published var hidden = false { didSet { order() } }
    @Published var renaming:String?
    @Published private(set) var held:Change?
    @Published private(set) var usage:(used:Int64,total:Int64)?
    @Published private(set) var work:(text:String,share:Double)?
    @Published var said:String?
    @Published private(set) var past:[GuestPlace] = []
    @Published private(set) var next:[GuestPlace] = []
    @Published var previewing:URL?
    /// The folders beside each other, from the first to the one that is open.
    @Published private(set) var trail:[GuestPlace] = []
    private(set) var home = "/root"
    private var all:[GuestItem] = [], load:Task<Void,Never>?, watch:Task<Void,Never>?, find:Task<Void,Never>?, guest:Set<AnyCancellable> = [], told = "", began = false

    init(_ state:NativeState,_ session:ComputerSession) {
        self.state = state; self.session = session; files = GuestFiles(session.link) { name in try await session.start(name) }
        view = View(rawValue:UserDefaults.standard.string(forKey:"computer.files.view") ?? "") ?? .grid
    }
    /// Where the next window goes first, when it was opened for that.
    static var wanted:GuestPlace?
    func begin() {
        guard !began else { return }; began = true
        let asked = Self.wanted; Self.wanted = nil
        if let asked = asked ?? where_() { go(asked,keeps:false) }
        Task {
            if let text = try? await session.link.run("printf %s \"$HOME\"",input:nil,seconds:15,heard:{ _,_ in }).text, text.hasPrefix("/") { home = text }
            if trail.isEmpty { go(where_() ?? .folder(home),keeps:false) }
            state.program.changedIDs.sink { [weak self] _ in self?.follow() }.store(in:&guest)
        }
    }
    func end() { load?.cancel(); watch?.cancel(); find?.cancel(); guest = [] }

    // MARK: Where one is

    /// The field with the path in the program's own window.
    private var line:PartNode? { state.program.tree.visible.first { $0.kind == .entry && (guestText($0.id).hasPrefix("/") || guestText($0.id).contains("://") || guestText($0.id).hasPrefix("~")) } }
    private func guestText(_ id:String) -> String { state.program.texts[id]?.text ?? state[id]?.text ?? "" }
    private func where_() -> GuestPlace? { line.flatMap { GuestPlace.read(guestText($0.id),home:home) } }
    /// The program went somewhere by itself, for example because another one asked it to.
    private func follow() {
        guard let line, let place = GuestPlace.read(guestText(line.id),home:home) else { return }
        let text = guestText(line.id)
        guard text != told else { return }
        told = text; if place != self.place { go(place,tells:false) }
    }
    private static func address(_ place:GuestPlace) -> String { switch place { case .folder(let path): path; case .applications: "menu://applications/"; case .trash: "trash:///"; case .recent: "recent:///"; case .network: "network:///"; case .computer: "computer:///" } }
    func go(_ next:GuestPlace,keeps:Bool = true,tells:Bool = true) {
        if next == place, !all.isEmpty { return }
        if keeps { past.append(place); self.next = [] }
        place = next; chosen = []; renaming = nil; words = ""; items = []; all = []; problem = nil
        if case .folder(let path) = next {
            if let at = trail.firstIndex(of:next) { trail = Array(trail.prefix(at + 1)) }
            else if case .folder(let last)? = trail.last, (path as NSString).deletingLastPathComponent == last { trail.append(next) }
            else { trail = [next] }
            if tells, let line { let old = guestText(line.id); if old != path { told = path; state.program.edit(line.id,from:0,to:old.unicodeScalars.count,put:path); state.program.press(line.id) } }
        } else { trail = [next] }
        read(); see()
    }
    func back() { guard let last = past.popLast() else { return }; next.append(place); go(last,keeps:false) }
    func forward() { guard let one = next.popLast() else { return }; let rest = next; past.append(place); go(one,keeps:false); next = rest }
    var above:GuestPlace? { if case .folder(let path) = place, path != "/" { .folder((path as NSString).deletingLastPathComponent) } else { nil } }
    var folder:String? { if case .folder(let path) = place { path } else { nil } }

    /// Something changed while it was still being read, so it is read once more afterwards instead of beginning again and again.
    private var again_ = false
    func read(quiet:Bool = false) {
        if quiet, loading { again_ = true; return }
        load?.cancel(); if !quiet { loading = true }
        load = Task { [place] in
            do {
                let found = try await files.list(place)
                guard !Task.isCancelled, place == self.place else { return }
                all = found; problem = nil; loading = false; order()
                let there = Set(found.map(\.id)); chosen = chosen.intersection(there)
                if again_ { again_ = false; read(quiet:true); return }
                if let folder = folder { usage = try? await files.usage(folder) } else { usage = nil }
            } catch is CancellationError {} catch { guard place == self.place else { return }; problem = GuestProblem.from(error); loading = false; all = []; order() }
        }
    }
    /// Somebody else changed something in it.
    private func see() {
        watch?.cancel()
        watch = Task { [place,files] in for await _ in files.watch(place) { guard !Task.isCancelled, place == self.place else { return }; read(quiet:true) } }
    }
    private func order() { guard words.isEmpty else { return }; items = GuestItem.sorted(all.filter { hidden || !$0.hidden },by:sort,ascending:rising) }
    private func look() {
        find?.cancel(); let text = words.trimmingCharacters(in:.whitespaces)
        guard !text.isEmpty else { searching = false; order(); return }
        // What is here is there at once. What lies deeper comes by and by.
        items = GuestItem.sorted(all.filter { $0.name.localizedCaseInsensitiveContains(text) },by:sort,ascending:rising)
        guard let folder else { return }
        searching = true
        find = Task {
            try? await Task.sleep(for:.milliseconds(350)); guard !Task.isCancelled else { return }
            var seen = Set(items.map(\.id))
            do { for try await one in files.search(text,in:folder) { guard !Task.isCancelled else { return }; if seen.insert(one.id).inserted { items.append(one) } } } catch is CancellationError { return } catch { said = GuestProblem.from(error).errorDescription }
            searching = false
        }
    }

    // MARK: What is chosen

    var picked:[GuestItem] { items.filter { chosen.contains($0.id) } }
    private var paths:[String] { picked.compactMap(\.path) }
    func open(_ item:GuestItem) {
        TouchFeedback.shared.play(.traitTick)
        switch item.kind {
        case .folder,.volume: if let path = item.path { go(.folder(path)) }
        case .program: Task { do { try await files.launch(item) } catch { say(error) } }
        case .link: if item.broken { said = ComputerAgent.say("This link leads nowhere.") } else if let path = item.path { Task { if let there = try? await session.link.look(path), there.kind == .folder { go(.folder(path)) } else { start(item) } } }
        default: start(item)
        }
    }
    /// With the program of the computer that is for it.
    func start(_ item:GuestItem) {
        guard let path = item.path else { return }
        Task { do { let run = try await session.link.run(FilesModel.opener,input:Data((path + "\0").utf8),seconds:30) { _,_ in }; if run.status != 0 { quick(item) } } catch { say(error) } }
    }
    /// The name goes over as data and is never part of the command. The program itself has to outlive it.
    private static let opener = "f=$(tr -d '\\000'; printf x); f=${f%x}; [ -e /run/dot/desk ] && . /run/dot/desk; export DISPLAY=\"${DISPLAY:-:7}\"; if command -v gio >/dev/null; then exec gio open \"$f\"; elif command -v xdg-open >/dev/null; then exec xdg-open \"$f\"; else exit 3; fi"
    func quick(_ item:GuestItem) {
        guard item.kind == .file || item.kind == .link, let path = item.path else { open(item); return }
        work = (item.name,0)
        Task {
            defer { work = nil }
            do {
                let folder = FileManager.default.temporaryDirectory.appending(path:"look-" + UUID().uuidString,directoryHint:.isDirectory); try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                let copy = folder.appending(path:item.name); try await session.link.fetch(path,to:copy,most:200 << 20) { share in Task { @MainActor in if self.work != nil { self.work = (item.name,share) } }; return true }
                previewing = copy
            } catch { say(error) }
        }
    }
    func say(_ error:any Error) { guard !(error is CancellationError) else { return }; said = GuestProblem.from(error).errorDescription; TouchFeedback.shared.play(.effortLimit) }
    private func run(_ text:String = "",_ act:@escaping (@escaping @Sendable (Double)->Void) async throws -> Void) {
        if !text.isEmpty { work = (text,0) }
        Task { do { try await act { share in Task { @MainActor in if self.work != nil { self.work = (text,share) } } } } catch { say(error) }; work = nil; read(quiet:true) }
    }
    func hold(cut:Bool) { held = Change(paths:paths,cut:cut); TouchFeedback.shared.play(.traitSnap); picking = false }
    func paste() {
        guard let held, let folder else { return }
        run(ComputerAgent.say(held.cut ? "Moving" : "Copying")) { [files] share in if held.cut { try await files.move(held.paths,to:folder,progress:share); await MainActor.run { self.held = nil } } else { try await files.copy(held.paths,to:folder,progress:share) } }
    }
    func drop(_ paths:[String],in folder:String,copies:Bool) {
        let paths = paths.filter { $0 != folder && !(folder + "/").hasPrefix($0 + "/") && ($0 as NSString).deletingLastPathComponent != folder }
        guard !paths.isEmpty else { return }
        run(ComputerAgent.say(copies ? "Copying" : "Moving")) { [files] share in if copies { try await files.copy(paths,to:folder,progress:share) } else { try await files.move(paths,to:folder,progress:share) } }
    }
    func bring(_ urls:[URL],in folder:String) {
        run(ComputerAgent.say("Copying")) { [session] share in
            for (at,url) in urls.enumerated() {
                let open = url.startAccessingSecurityScopedResource(); defer { if open { url.stopAccessingSecurityScopedResource() } }
                let stem = (url.lastPathComponent as NSString).deletingPathExtension, ending = url.pathExtension
                var path = (folder as NSString).appendingPathComponent(url.lastPathComponent)
                for n in 2..<100 { if try await session.link.look(path) == nil { break }; path = (folder as NSString).appendingPathComponent("\(stem) \(n)" + (ending.isEmpty ? "" : "." + ending)) }
                try await session.link.send(url,to:path) { part in share((Double(at) + part) / Double(urls.count)); return true }
            }
        }
    }
    func make(folder isFolder:Bool) {
        guard let folder else { return }
        let name = ComputerAgent.say(isFolder ? "New folder" : "New document") + (isFolder ? "" : ".txt")
        Task { do {
            let path = (folder as NSString).appendingPathComponent(name), made = isFolder ? try await files.makeFolder(path,collision:.keepBoth) : try await files.makeFile(path,collision:.keepBoth)
            all = try await files.list(place); order(); if let one = all.first(where:{ $0.path == made }) { chosen = [one.id]; renaming = one.id }
        } catch { say(error) } }
    }
    func rename(_ item:GuestItem,_ name:String) {
        renaming = nil; let name = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let path = item.path, !name.isEmpty, name != item.name else { return }
        guard !name.contains("/"), name != ".", name != ".." else { said = ComputerAgent.say("A name cannot have a slash in it."); return }
        run { [files] _ in try await files.rename(path,to:name) }
    }
    func throwAway() {
        let paths = paths; guard !paths.isEmpty else { return }
        TouchFeedback.shared.play(.delete); let gone = chosen; withAnimation(Kit.spring) { items.removeAll { gone.contains($0.id) } }; picking = false
        run { [files] _ in try await files.trash(paths) }
    }
    func duplicate() { guard let folder else { return }; let paths = paths; run(ComputerAgent.say("Copying")) { [files] share in try await files.copy(paths,to:folder,progress:share) } }
    func restore() { let all = picked; run { [files] _ in for one in all { try await files.restore(one) } } }
    func erase() { let all = picked; run { [files] _ in for one in all { try await files.erase(one) } } }
    func empty() { run { [files] _ in try await files.empty() } }
}

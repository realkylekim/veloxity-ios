import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// The files of a computer. One can be opened and shared here, and others can be sent there.
struct ComputerFiles:View {
    let session:ComputerSession
    private let home:String
    @State private var folder:String
    init(session:ComputerSession) { self.session = session; home = (session.link as? LinuxLink)?.home ?? "~"; _folder = State(initialValue:home) }
    @State private var files:[ComputerFile] = []
    @State private var faces:[String:FolderFace] = [:]
    @AppStorage("computer.files.list") private var listed = false
    @Environment(\.dynamicTypeSize) private var type
    @State private var loading = true
    @State private var fault = ""
    @State private var picking = false
    @State private var styled:String?
    @State private var shown:URL?
    @State private var moving:(name:String,share:Double)?
    @State private var job:Task<Void,Never>?
    @Environment(\.dismiss) private var dismiss
    private func say(_ key:String) -> String { ComputerAgent.say(key) }
    private func place(_ name:String) -> String { folder.hasSuffix("/") ? folder + name : folder + "/" + name }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    if let moving { VStack(alignment:.leading,spacing:8) { Text(verbatim:moving.name).font(.face(.subheadline)).lineLimit(1).truncationMode(.middle); ProgressView(value:min(1,max(0,moving.share))).tint(SheetKit.tint) } }
                    if !fault.isEmpty { Text(verbatim:fault).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }
                    if folder != home { trail }
                    if listed { LazyVStack(spacing:2) { ForEach(files,id:\.name) { entry($0) } } }
                    else { LazyVGrid(columns:[GridItem(.adaptive(minimum:type.isAccessibilitySize ? 150 : 94,maximum:type.isAccessibilitySize ? 220 : 132),spacing:8,alignment:.top)],spacing:16) { ForEach(files,id:\.name) { entry($0) } } }
                    if !loading, files.isEmpty, fault.isEmpty { VStack(spacing:10) { FolderPicture(place:"folder",side:96).opacity(0.6); Text(verbatim:say("This folder is empty. Send a file here with the plus.")).font(.face(.footnote)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.center) }.frame(maxWidth:.infinity).padding(.top,40) }
                }.padding(.horizontal,16).padding(.vertical,12)
            }
            .buttonStyle(.plain).background(SheetKit.paper.ignoresSafeArea())
            .overlay { if loading { ProgressView() } }
            .dropDestination(for:URL.self) { urls,_ in guard moving == nil else { return false }; send(urls.filter(\.isFileURL)); return true }
            .navigationTitle(folder == home ? say("Files") : String(folder.split(separator:"/").last ?? "/")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button { dismiss() } label:{ Image(icon:"xmark") }.accessibilityLabel(L10n.string("Close",table:.common)) }
                ToolbarItem(placement:.primaryAction) { Button { TouchFeedback.shared.play(.detent); withAnimation(.easeOut(duration:0.2)) { listed.toggle() } } label:{ Image(icon:listed ? "square.grid.2x2" : "list.bullet") }.accessibilityLabel(say(listed ? "Show as icons" : "Show as a list")) }
                ToolbarItem(placement:.primaryAction) { Button { picking = true } label:{ Image(icon:"plus") }.accessibilityLabel(say("Send a file here")).disabled(moving != nil) }
            }
            .fileImporter(isPresented:$picking,allowedContentTypes:[.item],allowsMultipleSelection:true) { if case .success(let urls) = $0 { send(urls) } }
        }
        .quickLookPreview($shown)
        .sheet(isPresented:Binding(get:{ styled != nil },set:{ if !$0 { styled = nil } })) { if let styled { FolderSheet(session:session,path:styled) { Task { await load() } } } }
        .task(id:folder) { await load() }
        .onDisappear { job?.cancel() }
    }
    /// The way from home to here. Every step of it can be pressed.
    private var trail:some View {
        let inside = folder.hasPrefix(home) && home != "~", rest = (inside ? String(folder.dropFirst(home.count)) : folder).split(separator:"/").map(String.init)
        return ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:4) {
                Button { go(inside ? home : "/") } label:{ FolderPicture(place:inside ? "home" : "folder",side:26).frame(minWidth:40,minHeight:40) }.accessibilityLabel(say(inside ? "Files" : "Folder above"))
                ForEach(rest.indices,id:\.self) { n in
                    Image(icon:"chevron.forward").font(.face(size:10)).foregroundStyle(SheetKit.soft).accessibilityHidden(true)
                    Button { go((inside ? home : "") + "/" + rest[...n].joined(separator:"/")) } label:{ Text(verbatim:rest[n]).font(.face(.subheadline)).foregroundStyle(n == rest.count - 1 ? SheetKit.ink : SheetKit.soft).padding(.horizontal,4).frame(minHeight:40) }.disabled(n == rest.count - 1)
                }
            }
        }.defaultScrollAnchor(.trailing,for:.initialOffset)
    }
    @ViewBuilder private func entry(_ file:ComputerFile) -> some View {
        let path = place(file.name), open = file.kind == .folder, size = file.kind == .file ? FileTools.size(file.size) : ""
        Button { open ? go(path) : fetch(file) } label:{
            if listed {
                HStack(spacing:14) {
                    picture(file,path,40)
                    Text(verbatim:file.name).font(.face(.body)).foregroundStyle(SheetKit.ink).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.leading)
                    Spacer(minLength:8)
                    Text(verbatim:size).font(.face(.footnote)).foregroundStyle(SheetKit.soft).monospacedDigit().layoutPriority(1)
                }.frame(minHeight:52).contentShape(Rectangle())
            } else {
                VStack(spacing:4) {
                    picture(file,path,72)
                    Text(verbatim:file.name).font(.face(.footnote)).foregroundStyle(SheetKit.ink).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
                    if !size.isEmpty { Text(verbatim:size).font(.face(.caption)).foregroundStyle(SheetKit.soft).monospacedDigit() }
                }.frame(maxWidth:.infinity,alignment:.top).contentShape(Rectangle())
            }
        }
        .modifier(Drags(on:file.kind == .file) { ComputerDrag.item(path,session) })
        .contextMenu {
            Button { open ? go(path) : fetch(file) } label:{ Label { Text(verbatim:say(open ? "Open" : "Quick Look")) } icon:{ Image(icon:open ? "folder" : "eye") } }
            if open, session.link is LinuxLink { Button { styled = path } label:{ Label { Text(verbatim:say("Folder appearance")) } icon:{ Image(icon:"paintbrush") } } }
        }
    }
    @ViewBuilder private func picture(_ file:ComputerFile,_ path:String,_ side:CGFloat) -> some View {
        if file.kind == .folder {
            let face = faces[file.name]
            if let own = face?.picture.flatMap(UIImage.init(data:)) { Image(uiImage:own).resizable().interpolation(.high).scaledToFit().frame(width:side,height:side) }
            else { FolderPicture(look:face?.look ?? FolderLook(),place:FolderPlace.place(for:file.name,path:path,home:home),side:side) }
        } else { FilePicture(file:file,path:path,side:side,link:session.link as? LinuxLink) }
    }
    private func go(_ next:String) { files = []; faces = [:]; loading = true; folder = next }
    private func load() async {
        loading = true; fault = ""
        do {
            let found = try await session.link.list(folder)
            guard !Task.isCancelled else { return }
            files = found.filter { !$0.name.hasPrefix(".") }.sorted { ($0.kind == .folder) != ($1.kind == .folder) ? $0.kind == .folder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch { if !Task.isCancelled { fault = ComputerText.fault(error) } }
        loading = false
        // The looks people gave their folders come after the names, so that nobody waits for them.
        if let link = session.link as? LinuxLink, session.parts || link.home == "/home/dot", let found = try? await link.faces(in:folder), !Task.isCancelled { faces = found }
    }
    private func moved(_ name:String) -> @Sendable (Double)->Bool { { share in Task { @MainActor in if moving != nil { moving = (name,share) } }; return !Task.isCancelled } }
    private func fetch(_ file:ComputerFile) {
        guard moving == nil else { return }
        moving = (file.name,0); fault = ""
        let from = place(file.name)
        job = Task {
            defer { moving = nil }
            do {
                let home = FileManager.default.temporaryDirectory.appending(path:"computer-" + UUID().uuidString,directoryHint:.isDirectory), to = home.appending(path:(file.name as NSString).lastPathComponent)
                try FileManager.default.createDirectory(at:home,withIntermediateDirectories:true)
                try await session.link.fetch(from,to:to,most:2 << 30,moved:moved(file.name))
                guard !Task.isCancelled else { return }
                shown = to
            } catch { if !Task.isCancelled { fault = ComputerText.fault(error) } }
        }
    }
    /// A name that is taken gets a number. Nothing there is written over.
    private func free(_ name:String) -> String {
        let taken = Set(files.map(\.name)), base = (name as NSString).deletingPathExtension, end = (name as NSString).pathExtension
        guard taken.contains(name) else { return name }
        var n = 2; while taken.contains("\(base) \(n)" + (end.isEmpty ? "" : "." + end)) { n += 1 }
        return "\(base) \(n)" + (end.isEmpty ? "" : "." + end)
    }
    private func send(_ urls:[URL]) {
        fault = ""
        job = Task {
            defer { moving = nil }
            for url in urls {
                let open = url.startAccessingSecurityScopedResource(); defer { if open { url.stopAccessingSecurityScopedResource() } }
                moving = (url.lastPathComponent,0)
                do { try await session.link.send(url,to:place(free(url.lastPathComponent)),moved:moved(url.lastPathComponent)) } catch { fault = ComputerText.fault(error); return }
                await load()
            }
            TouchFeedback.shared.play(.success)
        }
    }
}

/// A file as what is in it, where that can be shown, and otherwise as the kind it is.
private struct FilePicture:View {
    let file:ComputerFile, path:String, side:CGFloat, link:LinuxLink?
    @State private var image:UIImage?
    private var kind:String { FileKind.name(file.name) }
    var body:some View {
        ZStack {
            if let image {
                Image(uiImage:image).resizable().interpolation(.high).scaledToFit().clipShape(RoundedRectangle(cornerRadius:side * 0.07,style:.continuous))
                    .overlay { RoundedRectangle(cornerRadius:side * 0.07,style:.continuous).strokeBorder(.white.opacity(0.18),lineWidth:0.5) }.shadow(color:.black.opacity(0.28),radius:side * 0.04,y:side * 0.025)
                    .overlay { if kind == "video" { Image(icon:"play.fill").font(.face(size:side * 0.2)).foregroundStyle(.white).shadow(radius:3) } }
                    .padding(side * 0.05).transition(.opacity)
            } else { Image("os.file." + kind).resizable().interpolation(.high) }
        }
        .frame(width:side,height:side).accessibilityHidden(true)
        .task(id:path) { guard file.kind == .file, let link, ["image","pdf","video"].contains(kind) else { return }; let made = await FileLooks.shared.look(file,path,link); withAnimation(.easeOut(duration:0.18)) { image = made } }
    }
}
/// The small pictures of files, made from the files themselves. One is fetched at a time, and only small ones are.
@MainActor private final class FileLooks {
    static let shared = FileLooks()
    private let kept = NSCache<NSString,UIImage>()
    private var none:Set<String> = [], last:Task<UIImage?,Never>?
    init() { kept.countLimit = 200 }
    func look(_ file:ComputerFile,_ path:String,_ link:LinuxLink) async -> UIImage? {
        let key = "\(ObjectIdentifier(link))|\(path)|\(file.size)|\(file.changed.timeIntervalSince1970)"
        if let hit = kept.object(forKey:key as NSString) { return hit }
        guard (1...12 << 20).contains(file.size), !none.contains(key) else { return nil }
        let before = last
        let mine = Task { () -> UIImage? in
            _ = await before?.value
            guard !Task.isCancelled else { return nil }
            let copy = DeviceHelp.temporary(path); defer { try? FileManager.default.removeItem(at:copy) }
            guard (try? await link.fetch(path,to:copy,most:12 << 20,moved:{ _ in !Task.isCancelled })) != nil, (try? DeviceThumbnail.check(copy)) != nil, let text = try? await DeviceThumbnail.make(copy,size:256) else { return nil }
            return Data(base64Encoded:text).flatMap(UIImage.init(data:))
        }
        last = mine
        let made = await withTaskCancellationHandler { await mine.value } onCancel:{ mine.cancel() }
        if let made { kept.setObject(made,forKey:key as NSString) } else if !Task.isCancelled { none.insert(key) }
        return made
    }
}

/// Files can be dragged away, folders are only opened.
private struct Drags:ViewModifier { let on:Bool, item:()->NSItemProvider; func body(content:Content) -> some View { if on { content.onDrag(item) } else { content } } }

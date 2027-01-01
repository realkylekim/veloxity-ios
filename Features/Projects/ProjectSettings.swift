import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// Everything about one project in one place. A change is kept as it is made, so there is nothing to save.
struct ProjectSettings:View {
    let id:UUID, close:()->Void
    /// Leaves the project first, then does it.
    let leave:(@escaping ()->Void)->Void
    @State private var draft:Project
    @State private var tab = 0
    @State private var picking = false
    @State private var problem = ""
    @State private var adding:Adding?
    @State private var note = ""
    @State private var photo:PhotosPickerItem?
    @State private var asking = false
    @State private var choosing:Int?
    private enum Adding { case choose, note }
    @State private var files = false
    @State private var photos = false
    @FocusState private var naming:Bool

    init(_ project:Project,close:@escaping ()->Void,leave:@escaping (@escaping ()->Void)->Void) {
        id = project.id; self.close = close; self.leave = leave
        _draft = State(initialValue:project)
    }
    private func text(_ key:String) -> String { L10n.string(key,table:.common) }

    var body:some View {
        SheetPage(title:text("Settings"),close:{ rename(); close() }) {
            identity
            TabsRow(titles:[text("General"),text("Notifications"),text("Usage")],index:$tab).frame(maxWidth:.infinity)
            switch tab {
            case 0: general
            case 1: notifications
            default: usage
            }
        }
        .onChange(of:draft) { old,new in if old.name == new.name { store(new) } }
        .onReceive(NotificationCenter.default.publisher(for:ProjectDesk.changed)) { _ in
            guard let now = ProjectDesk.shared.project(id) else { return }
            draft.spent = now.spent; draft.errands = now.errands; draft.context = now.context
        }
        .fileImporter(isPresented:$files,allowedContentTypes:[.pdf,.plainText,.image,.commaSeparatedText,.json,.sourceCode],allowsMultipleSelection:true) { result in
            for url in (try? result.get()) ?? [] { take(url) }
        }
        .photosPicker(isPresented:$photos,selection:$photo,matching:.images)
        .onChange(of:photo) { _,item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type:Data.self) {
                    let kind = item.supportedContentTypes.first ?? .jpeg
                    keep(DraftFile(name:"photo." + (kind.preferredFilenameExtension ?? "jpg"),mime:kind.preferredMIMEType ?? "image/jpeg",bytes:data))
                }
                photo = nil
            }
        }
    }

    private var identity:some View {
        VStack(spacing:12) {
            Button {
                withAnimation(.spring(response:0.36,dampingFraction:0.84)) { picking.toggle() }
                TouchFeedback.shared.play(picking ? .expand : .retract)
            } label:{ ProjectBadge(project:draft,side:68) }
                .buttonStyle(.plain).accessibilityLabel(text("Choose an icon"))
            TextField(text("Project name"),text:$draft.name).font(Font(TideTheme.serif(26,.regular,.title2))).multilineTextAlignment(.center)
                .submitLabel(.done).focused($naming).onSubmit(rename).onChange(of:naming) { _,on in if !on { rename() } }
            if !problem.isEmpty { Text(problem).font(.face(.footnote)).foregroundStyle(.red).multilineTextAlignment(.center) }
            if picking { picker.transition(.scale(scale:0.94,anchor:.top).combined(with:.opacity)) }
        }
        .frame(maxWidth:.infinity)
    }
    private var picker:some View {
        VStack(spacing:14) {
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),count:7),spacing:4) {
                ForEach(Project.icons,id:\.self) { name in
                    Button { draft.icon = name; TouchFeedback.shared.play(.detent) } label:{
                        Mark(name:name,size:21).foregroundStyle(name == draft.icon ? Color(uiColor:draft.color) : SheetKit.ink).frame(maxWidth:.infinity,minHeight:44)
                            .background(name == draft.icon ? Color(uiColor:draft.color).opacity(0.15) : .clear,in:RoundedRectangle(cornerRadius:12,style:.continuous))
                    }
                    .buttonStyle(.plain).accessibilityLabel(name.replacingOccurrences(of:".",with:" "))
                }
            }
            HStack {
                ForEach(Project.tints,id:\.rawValue) { tint in
                    Button { draft.tint = tint.rawValue; TouchFeedback.shared.play(.detent) } label:{
                        Circle().fill(Color(uiColor:tint.pigment.color)).frame(width:26,height:26)
                            .overlay { if tint.rawValue == draft.tint { Circle().strokeBorder(SheetKit.ink,lineWidth:2).frame(width:34,height:34) } }.frame(maxWidth:.infinity,minHeight:44)
                    }
                    .buttonStyle(.plain).accessibilityLabel(tint.name)
                }
            }
        }
        .padding(12).background(SheetKit.plate,in:RoundedRectangle(cornerRadius:SheetKit.corner,style:.continuous))
    }

    // MARK: General

    @ViewBuilder private var general:some View {
        Plate(title:words("Instructions (optional)")) {
            SheetEditor(hint:words("How you’d like Veloxity to work in this project"),text:Binding { draft.instructions ?? "" } set:{ draft.instructions = $0.isEmpty ? nil : $0 },least:104)
        }
        Plate(title:text("Context (optional)")) {
            ForEach(draft.context) { item in
                HStack(spacing:14) {
                    Mark(name:item.text == nil ? "doc" : "text.bubble").frame(width:24)
                    Text(item.title).font(.face(.body)).lineLimit(1).truncationMode(.middle).frame(maxWidth:.infinity,alignment:.leading)
                    Button { withAnimation(.snappy(duration:0.28)) { draft.context.removeAll { $0.id == item.id } }; TouchFeedback.shared.play(.delete) } label:{
                        Mark(name:"xmark",size:14).foregroundStyle(SheetKit.soft).frame(width:44,height:44)
                    }
                    .accessibilityLabel(text("Remove") + " " + item.title)
                }
                .padding(.leading,16).padding(.trailing,4).padding(.vertical,5)
                PlateLine(inset:54)
            }
            if adding == .note {
                SheetEditor(hint:text("Every task in this project can read it."),text:$note,least:88)
                HStack {
                    Button(text("Cancel")) { withAnimation(.snappy) { adding = nil; note = "" } }.foregroundStyle(SheetKit.soft)
                    Spacer()
                    Button(text("Add")) {
                        let clean = note.trimmingCharacters(in:.whitespacesAndNewlines)
                        guard !clean.isEmpty else { return }
                        withAnimation(.snappy) { draft.context.append(Project.Note(title:String(clean.prefix(60)),text:clean)); adding = nil; note = "" }
                        TouchFeedback.shared.play(.confirm)
                    }
                }
                .font(.face(.body)).padding(.horizontal,16).padding(.bottom,14)
            } else {
                PlateRow(icon:"plus",title:text("Add context"),action:{ withAnimation(.snappy(duration:0.3)) { adding = adding == .choose ? nil : .choose } })
                if adding == .choose {
                    HStack(spacing:8) {
                        for_("photo.on.rectangle",text("Photos")) { photos = true }
                        for_("doc",text("Files")) { files = true }
                        for_("square.and.pencil",text("Write a note")) { withAnimation(.snappy) { adding = .note } }
                    }
                    .padding(.horizontal,12).padding(.bottom,12).transition(.move(edge:.top).combined(with:.opacity))
                }
            }
        }
        Plate(note:words("“This iPhone” keeps every message and file of the project on the device.")) {
            choice(0,words("Runs on"),value:place(draft.place),options:Project.Place.allCases.map { (place($0),$0 == (draft.place ?? .automatic)) }) { draft.place = Project.Place.allCases[$0] }
        }
        Plate(title:words("Models"),note:words("Picking a model for tasks also applies to the ones still waiting.")) {
            choice(1,words("Main conversation"),value:model(draft.leadModel),options:models(draft.leadModel)) { draft.leadModel = pick($0) }
            PlateLine()
            choice(2,words("Tasks"),value:model(draft.taskModel),options:models(draft.taskModel)) { draft.taskModel = pick($0) }
        }
        .disabled(draft.place == .cloud).opacity(draft.place == .cloud ? 0.5 : 1)
        Plate {
            PlateRow(title:words("Continue tasks automatically when a usage limit ends")) { toggle(\.resumes,words("Continue tasks automatically when a usage limit ends")) }
            PlateLine()
            PlateRow(title:words("Let this project and other projects write to each other")) { toggle(\.talks,words("Let this project and other projects write to each other")) }
        }
        Plate(title:words("Goal")) { SheetEditor(hint:text("What do you want to work on? (optional)"),text:$draft.goal,least:88) }
        Plate {
            PlateRow(icon:"pin",title:text(draft.pinned ? "Unpin" : "Pin"),action:{ draft.pinned.toggle(); TouchFeedback.shared.play(.confirm) })
            PlateLine(inset:54)
            PlateRow(icon:"folder",title:text(draft.archived == true ? "Unarchive" : "Archive"),action:{
                let on = draft.archived != true
                leave { try? ProjectDesk.shared.update(id) { $0.archived = on ? true : nil } }
            })
            PlateLine(inset:54)
            PlateRow(icon:"trash",title:text("Delete"),destructive:true,action:{ withAnimation(.snappy) { asking.toggle() }; TouchFeedback.shared.play(.warning) })
            if asking {
                VStack(alignment:.leading,spacing:12) {
                    Text(words("Its conversation and tasks go to the trash. Chats you filed here stay where they are.")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft)
                    HStack {
                        Button(text("Cancel")) { withAnimation(.snappy) { asking = false } }.foregroundStyle(SheetKit.ink)
                        Spacer()
                        Button(role:.destructive) { leave { try? ProjectDesk.shared.delete(id) } } label:{ Text(words("Delete project")).font(.face(.body,.semibold)) }
                    }
                }
                .padding(16).transition(.move(edge:.top).combined(with:.opacity))
            }
        }
    }
    private func for_(_ icon:String,_ name:String,_ act:@escaping ()->Void) -> some View {
        Button(action:act) {
            VStack(spacing:7) { Mark(name:icon,size:21); Text(name).font(.face(.footnote)).lineLimit(1).minimumScaleFactor(0.8) }
                .frame(maxWidth:.infinity,minHeight:70).background(SheetKit.ink.opacity(0.05),in:RoundedRectangle(cornerRadius:12,style:.continuous))
        }
        .buttonStyle(.plain)
    }
    private func toggle(_ path:WritableKeyPath<Project,Bool?>,_ name:String) -> some View {
        Toggle("",isOn:Binding { draft[keyPath:path] == true } set:{ draft[keyPath:path] = $0 ? true : nil }).labelsHidden().accessibilityLabel(name)
    }
    /// The choices unfold under the row they belong to.
    @ViewBuilder private func choice(_ place:Int,_ title:String,value:String,options:[(String,Bool)],pick:@escaping (Int)->Void) -> some View {
        PlateRow(title:title,action:{ withAnimation(.snappy(duration:0.32)) { choosing = choosing == place ? nil : place }; TouchFeedback.shared.play(.tab) }) {
            Text(value).font(.face(.body)).foregroundStyle(SheetKit.soft).lineLimit(1)
            Mark(name:"chevron.down",size:14).foregroundStyle(SheetKit.soft).rotationEffect(.degrees(choosing == place ? 180 : 0))
        }
        if choosing == place {
            ForEach(Array(options.enumerated()),id:\.offset) { index,option in
                Button { pick(index); withAnimation(.snappy(duration:0.28)) { choosing = nil }; TouchFeedback.shared.play(.confirm) } label:{
                    HStack { Text(option.0).font(.face(.body)).multilineTextAlignment(.leading); Spacer(); if option.1 { Mark(name:"check",size:16).foregroundStyle(SheetKit.tint) } }
                        .padding(.leading,30).padding(.trailing,16).frame(minHeight:46).contentShape(Rectangle())
                }
                .buttonStyle(PlatePress())
            }
            .transition(.move(edge:.top).combined(with:.opacity))
        }
    }
    private func place(_ value:Project.Place?) -> String {
        switch value ?? .automatic {
        case .automatic: words("Default")
        case .device: words("This iPhone")
        case .cloud: "Veloxity Cloud"
        }
    }
    private var installed:[LocalModel] { LocalModel.installed.filter { !$0.adapter && !$0.invalid && $0.issue == nil } }
    private func model(_ id:String?) -> String { installed.first { $0.digest == id }?.name ?? words("Default") }
    private func models(_ id:String?) -> [(String,Bool)] { [(words("Default"),!installed.contains { $0.digest == id })] + installed.map { ($0.name,$0.digest == id) } }
    private func pick(_ index:Int) -> String? { index == 0 ? nil : installed[index - 1].digest }

    // MARK: Notifications

    private var notifications:some View {
        Plate(note:words("You’re only told when the project isn’t open on screen.")) {
            PlateRow(title:words("A task is finished")) { bell(\.notifies,words("A task is finished")) }
            PlateLine()
            PlateRow(title:words("A task couldn’t finish")) { bell(\.warns,words("A task couldn’t finish")) }
        }
    }
    private func bell(_ path:WritableKeyPath<Project,Bool?>,_ name:String) -> some View {
        Toggle("",isOn:Binding { draft[keyPath:path] == true } set:{ on in
            draft[keyPath:path] = on ? true : nil
            guard on else { return }
            Task {
                let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound,.badge])) ?? false
                if !granted { draft[keyPath:path] = nil; TouchFeedback.shared.play(.warning) }
            }
        }).labelsHidden().accessibilityLabel(name)
    }

    // MARK: Usage

    @ViewBuilder private var usage:some View {
        let spent = draft.spent ?? .init()
        if spent == .init() {
            InkState(kind:.chart,title:words("Nothing used yet"),detail:words("The time and words this project uses will add up here."))
        } else {
            Plate(note:words("Counted on this device since the project was last updated to this version.")) {
                figure(words("Time spent working"),Duration.seconds(spent.seconds).formatted(.units(allowed:[.hours,.minutes,.seconds],width:.abbreviated,maximumUnitCount:2)))
                PlateLine()
                figure(words("Tasks finished"),spent.tasks.formatted())
                PlateLine()
                figure(words("Messages answered"),spent.messages.formatted())
                PlateLine()
                figure(words("Words written"),spent.words.formatted())
                if spent.micros > 0 {
                    PlateLine()
                    figure(words("Cost"),(Double(spent.micros) / 1_000_000).formatted(.currency(code:"USD").precision(.fractionLength(2...4))))
                }
            }
        }
    }
    private func figure(_ title:String,_ value:String) -> some View {
        PlateRow(title:title) { Text(value).font(.face(.body)).monospacedDigit().foregroundStyle(SheetKit.soft) }
    }

    // MARK: Keeping it

    private func rename() {
        guard let now = ProjectDesk.shared.project(id), now.name != draft.name else { problem = ""; return }
        do { try ProjectDesk.shared.edit(id,to:draft,files:[:]); problem = "" }
        catch { problem = NativeWorkspace.readableError(error); draft.name = now.name }
    }
    private func store(_ next:Project) {
        do {
            try ProjectDesk.shared.update(id) { project in
                project.icon = next.icon; project.tint = next.tint; project.goal = next.goal; project.context = next.context; project.pinned = next.pinned
                project.instructions = next.instructions; project.leadModel = next.leadModel; project.taskModel = next.taskModel; project.place = next.place
                project.resumes = next.resumes; project.talks = next.talks; project.notifies = next.notifies; project.warns = next.warns
            }
        } catch { problem = NativeWorkspace.readableError(error) }
    }
    private func keep(_ file:DraftFile) {
        do {
            try ProjectDesk.shared.add(file,to:id)
            if let now = ProjectDesk.shared.project(id) { withAnimation(.snappy) { draft.context = now.context; adding = nil } }
            problem = ""
        } catch { problem = NativeWorkspace.readableError(error) }
    }
    private func take(_ url:URL) {
        guard url.startAccessingSecurityScopedResource() else { return }
        defer { url.stopAccessingSecurityScopedResource() }
        guard let size = try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 8 * 1024 * 1024, let data = try? Data(contentsOf:url) else {
            problem = text("Up to 6 files, 8 MB each"); return
        }
        keep(DraftFile(name:url.lastPathComponent,mime:UTType(filenameExtension:url.pathExtension)?.preferredMIMEType ?? "application/octet-stream",bytes:data))
    }
}

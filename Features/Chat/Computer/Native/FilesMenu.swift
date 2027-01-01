import UIKit

/// The menus of files, made from what is chosen right now.
@MainActor enum FilesMenu {
    private static func say(_ key:String) -> String { ComputerAgent.say(key) }
    private static func item(_ key:String,_ command:PartCommand,_ keys:String = "",danger:Bool = false,off:Bool = false,why:String? = nil,_ act:@escaping ()->Void) -> KitItem { KitItem(title:say(key),icon:command.glyph,keys:keys,danger:danger,off:off,note:why.map(say),act:act) }
    static func page(_ m:FilesModel) -> KitPage {
        let all = m.picked
        if all.isEmpty { return blank(m) }
        if m.place == .trash {
            return KitPage(groups:[[item("Put back",.restore) { m.restore() },item("Delete for good",.erase,danger:true) { ask(m,all.count) { m.erase() } }]])
        }
        let one = all.count == 1 ? all[0] : nil, inFolder = m.folder != nil
        guard all.allSatisfy({ $0.path != nil }) else { return KitPage(groups:one.map { app in [[item("Open",.open) { m.open(app) }]] } ?? []) }
        var quick:[KitItem] = []
        if inFolder { quick.append(item("Cut",.cut) { m.hold(cut:true) }) }
        quick.append(item("Copy",.copy) { m.hold(cut:false) })
        if let one, inFolder { quick.append(item("Rename",.rename) { m.renaming = one.id }) }
        if all.allSatisfy({ $0.kind == .file }) { quick.append(item("Share",.share) { share(m,all) }) }
        if all.allSatisfy({ $0.kind != .volume }) { quick.append(item("Trash",.trash,danger:true) { m.throwAway() }) }
        var groups:[[KitItem]] = []
        if let one {
            var open = [item("Open",.open) { m.open(one) }]
            if one.kind == .file { open.append(KitItem(title:say("Quick look"),icon:"eye") { m.quick(one) }) }
            if one.kind == .folder, let path = one.path { open.append(item("Open in terminal",.terminal) { terminal(m,path) }) }
            if m.place == .recent, let path = one.path { open.append(KitItem(title:say("Show its folder"),icon:"folder") { m.go(.folder((path as NSString).deletingLastPathComponent)) }) }
            groups.append(open)
        }
        var more = [item("Copy path",.copyPath) { UIPasteboard.general.string = all.compactMap(\.path).joined(separator:"\n"); TouchFeedback.shared.play(.confirm) }]
        if inFolder { more.insert(item("Duplicate",.duplicate) { m.duplicate() },at:0) }
        groups.append(more)
        if let one { groups.append([KitItem(title:say("Information"),icon:"info.circle",page:{ about(one) })]) }
        return KitPage(title:"",quick:quick.count >= 3 ? quick : [],groups:(quick.count >= 3 ? [] : [quick]) + groups)
    }
    /// The empty place between the files: what one makes, how it lies, and what is new.
    static func blank(_ m:FilesModel) -> KitPage {
        if m.place == .trash { return KitPage(groups:[[item("Empty the trash",.emptyTrash,danger:true,off:m.items.isEmpty,why:"The trash is empty.") { ask(m,m.items.count) { m.empty() } }],[view(m),sort(m)]]) }
        var first:[KitItem] = []
        if let folder = m.folder {
            first = [item("New folder",.newFolder) { m.make(folder:true) },item("New document",.newFile) { m.make(folder:false) },item("Paste",.paste,"⌘V",off:m.held == nil,why:"Copy or cut something first.") { m.paste() },item("Open in terminal",.terminal) { terminal(m,folder) }]
        }
        return KitPage(groups:[first,[sort(m),view(m),KitItem(title:say("Hidden files"),icon:"eye",mark:m.hidden ? .on : .off) { m.hidden.toggle() }],[item("Refresh",.refresh) { m.read() }] + (m.items.isEmpty ? [] : [item("Select all",.selectAll) { m.picking = true; m.chosen = Set(m.items.map(\.id)) }])].filter { !$0.isEmpty })
    }
    static let views:[(FilesModel.View,String,String)] = [(.grid,"Grid","square.grid.2x2"),(.list,"List","list.bullet"),(.columns,"Columns","columns"),(.gallery,"Gallery","gallery")]
    static func view(_ m:FilesModel) -> KitItem { KitItem(title:say("View"),icon:views.first { $0.0 == m.view }!.2,page:{ KitPage(groups:[views.map { one,name,icon in KitItem(title:say(name),icon:icon,mark:m.view == one ? .chosen : .none) { m.view = one } }]) }) }
    static func sort(_ m:FilesModel) -> KitItem {
        KitItem(title:say("Sort by"),icon:"arrow.up.arrow.down",page:{ KitPage(groups:[[(GuestItem.Sort.name,"Name"),(.date,"Date"),(.size,"Size"),(.kind,"Kind")].map { one,name in KitItem(title:say(name),mark:m.sort == one ? .chosen : .none) { m.sort = one } },[KitItem(title:say(m.rising ? "Ascending" : "Descending"),icon:m.rising ? "sort.up" : "sort.down") { m.rising.toggle() }]]) })
    }
    private static func about(_ one:GuestItem) -> KitPage {
        func line(_ key:String,_ value:String) -> KitItem { KitItem(title:say(key),keys:value) { UIPasteboard.general.string = value } }
        var all = [line("Kind",one.kind == .folder ? say("Folder") : one.mime)]
        if one.kind == .file { all.append(line("Size",FileTools.size(one.size))) }
        if one.changed > .distantPast { all.append(line("Changed",one.changed.formatted(date:.abbreviated,time:.shortened))) }
        if let target = one.target { all.append(line("Leads to",target)) }
        return KitPage(title:one.name,groups:[all],hint:one.path)
    }
    private static func terminal(_ m:FilesModel,_ path:String) {
        let run = "p=$(tr -d '\\000'; printf x); p=${p%x}; cd \"$p\" || exit 1; [ -e /run/dot/desk ] && . /run/dot/desk; export DISPLAY=\"${DISPLAY:-:7}\"; (setsid xterm >/dev/null 2>&1 &)"
        Task { do { let done = try await m.session.link.run(run,input:Data(path.utf8),seconds:20) { _,_ in }; if done.status != 0 { m.say(GuestProblem(.other,String(decoding:done.err,as:UTF8.self))) } } catch { m.say(error) } }
    }
    private static func share(_ m:FilesModel,_ all:[GuestItem]) {
        Task { do {
            let folder = FileManager.default.temporaryDirectory.appending(path:"share-" + UUID().uuidString,directoryHint:.isDirectory); try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            var urls:[URL] = []; for one in all { guard let path = one.path else { continue }; let copy = folder.appending(path:one.name); try await m.session.link.fetch(path,to:copy,most:.max) { _ in true }; urls.append(copy) }
            let sheet = UIActivityViewController(activityItems:urls,applicationActivities:nil); guard let top = NativeMount.top() else { return }
            sheet.popoverPresentationController?.sourceView = top.view; sheet.popoverPresentationController?.sourceRect = CGRect(x:top.view.bounds.midX,y:top.view.bounds.midY,width:1,height:1); top.present(sheet,animated:true)
        } catch { m.say(error) } }
    }
    /// What cannot be taken back is asked about first.
    static func ask(_ m:FilesModel,_ count:Int,_ act:@escaping ()->Void) {
        guard let window = UIApplication.shared.homeWindow else { return }
        KitAsk.open(window,title:String(format:say("Delete %lld items for good?"),count),text:say("They cannot be brought back."),answers:[.init(title:L10n.string("Delete",table:.common),look:.danger,act:act),.init(title:L10n.string("Cancel",table:.common),look:.soft)])
    }
}

import UIKit

/// What lies on the dock of a computer and what can be done with it.
extension SeamField {
    /// What is pinned, and behind it whatever else is open.
    func fillBar() {
        guard let session else { return }
        let open = order.sorted().compactMap { windows[$0] }.filter { $0.info.over == 0 && !$0.info.splash }
        var items = bar.shelf.row(session.programs).map { SeamBar.Item(id:$0.id,name:$0.name,image:SeamIcon.image($0,session.id),pinned:true) }
        for one in open {
            let known = program(one.info), id = known?.id ?? key(one.info)
            if !items.contains(where:{ $0.id == id }) { items.append(.init(id:id,name:known?.name ?? (one.info.program.isEmpty ? one.info.title : one.info.program),image:icon(one.id,small:false),pinned:false)) }
            let at = items.firstIndex { $0.id == id }!
            items[at].windows.append(one.id); if one.id == front { items[at].front = true }
        }
        // Windows that were put away have their own picture behind the line, with the sign of their program.
        items += open.filter { away.contains($0.id) }.map { one in .init(id:"~\(one.id)",name:one.words,image:minis[one.id] ?? icon(one.id,small:false),pinned:false,windows:[one.id],badge:minis[one.id] == nil ? nil : icon(one.id)) }
        for one in windows.values { one.called = program(one.info)?.name ?? ""; let next = icon(one.id); if let next, next !== one.picture { one.picture = next } }
        bar.fill(items)
    }
    func pick(_ item:SeamBar.Item) {
        TouchFeedback.shared.play(.detent)
        if item.mini, let id = item.windows.first { show(id); return }
        if views.on { overview(false) }
        guard !item.windows.isEmpty else { start(item.id); return }
        // Pressed again it goes through the windows of the same program.
        let at = item.windows.firstIndex(of:front).map { ($0 + 1) % item.windows.count } ?? item.windows.count - 1
        show(item.windows[at])
    }
    /// Its picture is taken before it goes, so that it is there while it flies to its place.
    func keep(_ id:UInt32) {
        if let whole = screen?.picture(id)?.image(most:256), whole.size.width > 0, whole.size.height > 0 {
            let side:CGFloat = 256, share = side * 0.9 / max(whole.size.width,whole.size.height), size = CGSize(width:whole.size.width * share,height:whole.size.height * share), at = CGRect(x:(side - size.width) / 2,y:side * 0.9375 - size.height,width:size.width,height:size.height)
            let form = UIGraphicsImageRendererFormat(); form.scale = 1; form.opaque = false
            minis[id] = UIGraphicsImageRenderer(size:CGSize(width:side,height:side),format:form).image { _ in UIBezierPath(roundedRect:at,cornerRadius:16).addClip(); whole.draw(in:at) }
        }
        fillBar()
    }
    /// The files of this computer open where thrown away things are.
    func openTrash() {
        guard let session else { return }
        if let one = order.reversed().compactMap({ windows[$0] }).first(where:{ $0.mount?.state.files != nil && !$0.elsewhere }) { one.mount?.state.files?.go(.trash); show(one.id); return }
        guard let files = session.programs.first(where:{ ProgramKnowledge.role($0.id) == .files }) else { return }
        FilesModel.wanted = .trash; start(files.id)
        DispatchQueue.main.asyncAfter(deadline:.now() + 20) { FilesModel.wanted = nil }
    }

    // MARK: Menus

    func menu(_ item:SeamBar.Item) -> KitPage {
        func say(_ key:String) -> String { ComputerAgent.say(key) }
        if item.mini, let id = item.windows.first {
            return KitPage(groups:[[KitItem(title:say("Bring back"),icon:"arrow.up.right") { [weak self] in self?.show(id) }],[KitItem(title:say("Close the window"),icon:"window.close") { [weak self] in self?.screen?.act("close",id) }]])
        }
        let known = session?.programs.contains { $0.id == item.id } ?? false, own = item.windows
        let list = own.compactMap { windows[$0] }.map { one in KitItem(title:one.words,mark:one.id == front ? .chosen : .none) { [weak self] in self?.show(one.id) } }
        var set:[KitItem] = []
        if known {
            let on = spaces.everywhere.contains(item.id)
            set.append(KitItem(title:say("Keep in the bar"),icon:"pin",mark:item.pinned ? .on : .off) { [weak self] in self?.pin(item.id,!item.pinned) })
            set.append(KitItem(title:say("On all desktops"),icon:"rectangle.on.rectangle",mark:on ? .on : .off) { [weak self] in self?.everywhere(item.id,!on) })
            if let session, let one = session.programs.first(where:{ $0.id == item.id }) { set.append(KitItem(title:say("Change the icon"),icon:"paintbrush") { [weak self] in IconSheet.show(one,session.id,from:self) }) }
        }
        let options = set.isEmpty ? [] : [KitItem(title:say("Options"),page:{ KitPage(groups:[set]) })], start = known ? [KitItem(title:say(own.isEmpty ? "Open" : "New window")) { [weak self] in self?.start(item.id) }] : []
        guard !own.isEmpty else { return KitPage(groups:[start,options].filter { !$0.isEmpty }) }
        let shown = own.filter { !away.contains($0) }
        var last = [KitItem(title:say("Show all windows")) { [weak self] in self?.overview(true) }]
        if !shown.isEmpty { last.append(KitItem(title:say("Hide")) { [weak self] in for id in shown { self?.screen?.act("hide",id) } }) }
        last.append(KitItem(title:say("Quit")) { [weak self] in for id in own { self?.screen?.act("close",id) } })
        return KitPage(groups:[list,start + options,last].filter { !$0.isEmpty })
    }
    /// The dock itself: where it lies and how windows are kept together.
    func dockMenu() -> KitPage {
        func say(_ key:String) -> String { ComputerAgent.say(key) }
        let sides = [(SeamBar.Side.bottom,"At the bottom"),(.left,"At the left"),(.right,"At the right")].map { side,title in KitItem(title:say(title),mark:bar.side == side ? .chosen : .none) { [weak self] in self?.placed?(side) } }
        return KitPage(groups:[stageMenu(),sides,[KitItem(title:say("Show all windows"),icon:"square.grid.2x2") { [weak self] in self?.overview(true) }]])
    }
}

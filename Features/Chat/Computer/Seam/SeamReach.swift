import GameController
import SwiftUI
import UIKit

/// How the windows of programs live inside of the panel that shows a computer.
extension ComputerPanel {
    func seams() {
        drawer.under = field.bar
        // The grip would lie on the corner of the menu.
        field.arranger.turned = { [weak self] on in self?.helm.aside = on }
        field.changed = { [weak self] in guard let self else { return }; if drawer.offered, field.windows.values.contains(where:{ !$0.isHidden }) { drawer.close() }; if level != .full { arrangeAgain() }; touchPoint(); if field.windows.values.contains(where:{ !$0.isHidden }) == false, level == .full, phase == .person { later(0.5) { [weak self] in self?.invite() } } }
        field.launch = { [weak self] in self?.apps() }
        helm.lies = { [weak self] frame in guard let self else { return }; field.knob = frame == .zero ? .zero : field.convert(frame,from:self) }
        field.failed = { [weak self] name,denied in guard let self else { return }; news.show(ComputerAgent.say(denied ? "This PC does not let %@ open by itself. Allow RemoteApp in its Remote Desktop policy." : "%@ could not be opened.",name),stays:false) }
        field.bar.side = UserDefaults.standard.string(forKey:"computer.dock.side").flatMap(SeamBar.Side.init) ?? .bottom
        field.emptied = { [weak self] in self?.arrangeAgain(); if let self, let session { show(session) } }
        if ComputerScenes.possible { field.detach = { [weak self] one in if let self, let session { ComputerScenes.open(session.id,window:one.id,program:field.program(one.info)?.id,title:one.info.title) } } }
        field.bar.keys = { [weak self] in self?.type() }; field.placed = { [weak self] in self?.dock($0) }
        field.bar.typed = ScreenHands.real
        for name in [Notification.Name.GCKeyboardDidConnect,.GCKeyboardDidDisconnect,ScreenHands.turned] { NotificationCenter.default.addObserver(self,selector:#selector(boards),name:name,object:nil) }
        NotificationCenter.default.addObserver(self,selector:#selector(restyled),name:SeamIcon.restyled,object:nil)
        // The file manager inside asks for what only this device can show.
        DeviceHelp.wish = { [weak self] wish in
            guard let self, let session, session.id == wish.computer, window != nil else { return false }
            switch wish.kind { case .look(let file): FileSheet.show(file,name:wish.name,from:self); case .style(let path): FolderSheet.show(session,path,from:self) }
            return true
        }
        hands.composing = { [weak self] text,at in guard let self else { return }; wording.show(text,above:CGRect(x:0,y:0,width:stage.bounds.width,height:stage.bounds.height - free.bottom)) }
        hands.pasting = { [weak self] in self?.bring() }
    }
    /// The size windows have when nothing moves. In small they keep it, and only the picture of one of them gets smaller.
    /// Nothing but the thin edge of a system window lies below: no reason to leave it free.
    var flush:Bool { (seamed ? field.solo : takesShape) && level == .full && UIDevice.current.userInterfaceIdiom == .pad && (window?.safeAreaInsets.bottom ?? 0) <= 24 }
    private var fieldRoom:CGSize {
        guard let window = superview else { return bounds.size }
        let area = whole, edge = edges, typing = (hands.isFirstResponder || field.writing) && !drawer.on && !finder.on
        _ = window
        return CGSize(width:max(120,area.width - edge.left - edge.right),height:max(120,area.height - max(8,edge.top) - max(flush ? 0 : edge.bottom,deckHigh,level == .full && typing ? max(board,hands.rowHigh) : 0)))
    }
    func seat(_ full:CGFloat) {
        let size = fieldRoom
        field.bar.grown = level == .full ? SeamBar.grown(size) : 1; field.edged = flush
        field.barRoom = field.solo || level == .full && (hands.isFirstResponder || field.writing) && board > 0 ? 0 : field.bar.high
        if field.bounds.size != size { field.bounds.size = size; field.layoutIfNeeded() }
        func mix(_ a:CGFloat,_ b:CGFloat) -> CGFloat { a + (b - a) * full }
        // Growing from one window to all of them, the frame that has to fit grows with it.
        let one = field.focus, all = field.bounds, focus = CGRect(x:mix(one.minX,all.minX),y:mix(one.minY,all.minY),width:max(1,mix(one.width,all.width)),height:max(1,mix(one.height,all.height)))
        let room = canvasRoom, fit = max(0.01,min(room.width / focus.width,room.height / focus.height) * zoom), wide = focus.width * fit, tall = focus.height * fit
        var by = movable
        by.x = min(max(0,(wide - room.width) / 2),max(-max(0,(wide - room.width) / 2),by.x)); by.y = min(max(0,(tall - room.height) / 2),max(-max(0,(tall - room.height) / 2),by.y))
        movable = by
        field.transform = CGAffineTransform(scaleX:fit,y:fit)
        field.center = CGPoint(x:room.midX + by.x + (all.midX - focus.midX) * fit,y:room.midY + by.y + (all.midY - focus.midY) * fit)
        // Whoever asks where the picture lies gets the frame of all windows.
        // Only now it is known where the background has to reach.
        if let all = field.superview { field.paper.frame = field.convert(all.bounds,from:all) }
        canvas.frame = field.frame
        touchPoint(); tellFold()
    }
    var drawerRoom:CGRect { let free = free; return CGRect(x:free.left,y:free.top + 8,width:max(100,bounds.width - free.left - free.right),height:max(100,bounds.height - free.top - 8 - max(board,free.bottom))) }

    // MARK: Programs

    func apps() {
        guard let session, level == .full, phase == .person else { helm.offerHand(); return }
        if hands.isFirstResponder { _ = hands.resignFirstResponder() }
        drawer.frame = bounds; drawer.area = drawerRoom
        helm.show(.grip)
        drawer.open(session,field.bar.shelf,{ [weak self] id in self?.field.start(id) },{ [weak self] shelf in self?.field.bar.shelf = shelf; shelf.save(session.id); self?.field.fillBar() })
        // What was installed since then is there the next time it opens, or right away when it is quick.
        Task { await session.reload() }
    }
    /// With nothing open there is one thing to do.
    private func invite() { guard seamed, !field.solo, level == .full, phase == .person, field.bar.waiting == nil, !drawer.on, field.windows.values.allSatisfy(\.isHidden) else { return }; apps(); drawer.offered = drawer.on }
    /// The ways to show the programs of a computer. Whatever is open stays as it is.
    func shapes(_ session:ComputerSession) -> [HelmPart] {
        guard session.parts, session.picture != nil else { return [] }
        let ways = [(ComputerShape.apps,"Apps","macwindow"),(.desktop,"Desktop","display")]
        let now = session.shape
        var all:[HelmPart] = [.pick(say("Show as"),ways.map { shape,title,icon in HelmItem(title:say(title),icon:icon,on:now == shape,closes:true) { [weak self] in self?.turn(session,shape) } },
            note:say(now == .apps ? "Every app has its own window. The desktop is not shown." : "The whole desktop with everything on it."))]
        if now == .apps, phase == .person {
            let now = field.percent, chosen = field.scale.percent, again:(Int?)->Void = { [weak self] next in self?.field.scale = SeamScale(percent:next); self?.helm.show(.panel) }
            let stage = field.stage.book
            var turns = [HelmItem(title:say("Stage Manager"),icon:"stage",on:stage.on,closes:false) { [weak self] in guard let self else { return }; self.field.stageTurn(!self.field.staged); self.helm.show(.panel) }]
            if stage.on { turns.append(HelmItem(title:say("Shortcuts and gestures"),icon:"command",closes:true) { [weak self] in self?.stageKeys() }) }
            all.append(.switches([turns[0]]))
            if stage.on {
                all.append(.pick(say("Recent workspaces"),[(StageBook.Show.auto,"When there is room"),(.always,"Always"),(.hidden,"Only from the edge")].map { show,title in HelmItem(title:say(title),icon:nil,on:stage.show == show,closes:false) { [weak self] in self?.field.stageShow(show); self?.helm.show(.panel) } },note:""))
                all.append(.pick(say("Side"),[(StageBook.Side.auto,"Automatic"),(.left,"At the left"),(.right,"At the right")].map { side,title in HelmItem(title:say(title),icon:nil,on:stage.side == side,closes:false) { [weak self] in self?.field.stageSide(side); self?.helm.show(.panel) } },note:""))
                all.append(.tiles([turns[1]]))
            }
            all.append(.chips(say("Size of the content"),[HelmItem(title:say("Automatic"),icon:nil,on:chosen == nil,closes:false) { again(nil) }] + SeamScale.steps.map { step in HelmItem(title:"\(step) %",icon:nil,on:chosen == step,closes:false) { again(step) } } + (chosen.map { SeamScale.steps.contains($0) } ?? true ? [] : [HelmItem(title:"\(now) %",icon:nil,on:true,closes:false) {}])
                + [HelmItem(title:say("Other size"),icon:"plus",closes:false) { [weak self] in self?.askScale(now,again) }]))
            all.append(.pick(say("Dock"),[(SeamBar.Side.bottom,"At the bottom"),(.left,"At the left"),(.right,"At the right")].map { side,title in HelmItem(title:say(title),icon:nil,on:field.bar.side == side,closes:false) { [weak self] in self?.dock(side); self?.helm.show(.panel) } },note:""))
            all += looks()
        }
        return all
    }
    /// How all pictures of programs look, here and on the computer.
    private func looks() -> [HelmPart] {
        let now = IconLook.now, again:(IconLook)->Void = { [weak self] next in TouchFeedback.shared.play(.detent); IconLook.now = next; self?.helm.show(.panel) }
        let names:[(IconLook.Face,String)] = [(.auto,"Automatic"),(.light,"Light"),(.dark,"Dark"),(.tinted,"Tinted"),(.mono,"One colour"),(.clear,"Clear glass")]
        var all:[HelmPart] = [.chips(say("Icons"),names.map { face,title in HelmItem(title:say(title),icon:nil,on:now.face == face,closes:false) { again(IconLook(face:face,tint:now.tint)) } })]
        if now.face == .tinted { all.append(.chips(say("Tint"),FolderLook.hues.map { hue in HelmItem(title:say(FolderSheet.colours[hue] ?? hue),icon:nil,on:now.tint == hue,closes:false) { again(IconLook(face:.tinted,tint:hue)) } })) }
        return all
    }
    @objc func boards() { field.bar.typed = ScreenHands.real }
    @objc func restyled() { if let session { IconGift.send(session,again:true) } }
    func dock(_ side:SeamBar.Side) { field.bar.side = side; UserDefaults.standard.set(side.rawValue,forKey:"computer.dock.side"); UIView.animate(withDuration:still ? 0 : 0.34,delay:0,usingSpringWithDamping:0.9,initialSpringVelocity:0,options:[.allowUserInteraction]) { self.field.rearrange(); self.arrangeAgain(); self.layoutIfNeeded() } }
    private func askScale(_ now:Int,_ done:@escaping (Int?)->Void) {
        guard let window else { return }
        KitAsk.open(window,title:say("Size of the content"),text:"\(SeamScale.range.lowerBound) – \(SeamScale.range.upperBound) %",entry:.init(text:"\(now)",keys:.numberPad,fits:{ Int($0).map(SeamScale.range.contains) ?? false }),
                    answers:[.init(title:L10n.string("OK",table:.common),look:.main,said:{ if let next = Int($0) { done(next) } }),.init(title:L10n.string("Cancel",table:.common))],style:.dark)
    }
    func turn(_ session:ComputerSession,_ shape:ComputerShape) {
        guard session.shape != shape else { return }
        let picture = stage.snapshotView(afterScreenUpdates:false)
        if let picture { picture.frame = stage.bounds; stage.addSubview(picture) }
        Task {
            do { try await session.turn(to:shape) } catch { news.show(say("The apps could not be shown by themselves, so the desktop is shown."),stays:false) }
            agent.repace()
            look(.screen)
            wasAwake = false
            show(session)
            UIView.animate(withDuration:0.22,delay:shape == .apps ? 0.35 : 0.1,options:[.curveEaseOut]) { picture?.alpha = 0 } completion:{ _ in picture?.removeFromSuperview() }
        }
    }
    /// What was copied on this device goes along when somebody pastes there. It is read only then.
    private func bring() {
        guard ClipWay.chosen.brings else { return }
        let board = UIPasteboard.general
        guard let session, let screen = session.screen, Self.sharer !== session || Self.shared != board.changeCount, board.hasStrings, let text = board.string else { return }
        Self.sharer = session; Self.shared = board.changeCount
        screen.copy(text)
    }
    /// What was copied on the computer. It has the original, with more than the words, so this must not go back there.
    func keep(_ text:String) {
        guard phase == .person else { return }
        ClipShelf.shared.add(text)
        guard ClipWay.chosen.keeps else { return }
        UIPasteboard.general.string = text
        Self.sharer = session; Self.shared = UIPasteboard.general.changeCount
    }
    /// What this device and that computer have in common.
    private static weak var sharer:ComputerSession?
    private static var shared = -1
}

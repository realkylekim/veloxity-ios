import UIKit

/// The Projects tab: its list, the open project and the task on top of it.
extension HomeController {
    func installProjects() {
        addChild(projects)
        view.install(projects.view)
        view.insertSubview(projects.view,belowSubview:lead)
        projects.view.pinEdges(to:view)
        projects.view.isHidden = true
        projects.didMove(toParent:self)
        projects.anchor = lead
        projects.footer = footer
        projects.open = { [weak self] in self?.openProject($0) }
        projects.create = { [weak self] in self?.showProjectSheet() }
        projects.edit = { [weak self] in self?.showProjectSheet($0) }
        projects.manageChats = { [weak self] in self?.openLibrary(.projects) }
        projects.failed = { [weak self] in self?.media.error($0) }
        projects.contentChanged = { [weak self] in self?.projectsChanged() }

        var look = UIButton.Configuration.tideGlass()
        look.cornerStyle = .capsule
        look.contentInsets = .init(top:5,leading:6,bottom:5,trailing:18)
        look.imagePadding = 9
        look.titleLineBreakMode = .byTruncatingTail
        projectPill.configuration = look
        projectPill.addAction(UIAction { [weak self] _ in
            guard let self, let id = projectID, let project = ProjectDesk.shared.project(id) else { return }
            showProjectSheet(project)
        },for:.touchUpInside)
        projectPill.isHidden = true
        projectPill.accessibilityIdentifier = "project-name"
        view.install(projectPill)
        NSLayoutConstraint.activate([
            projectPill.centerXAnchor.constraint(equalTo:view.safeAreaLayoutGuide.centerXAnchor),
            projectPill.centerYAnchor.constraint(equalTo:lead.centerYAnchor),
            projectPill.heightAnchor.constraint(equalToConstant:TideTheme.hit),
            projectPill.widthAnchor.constraint(lessThanOrEqualTo:view.safeAreaLayoutGuide.widthAnchor,constant:-2 * (TideTheme.hit + 32)),
            projectPill.widthAnchor.constraint(lessThanOrEqualToConstant:320)
        ])
    }
    func projectsChanged() {
        if let projectID, ProjectDesk.shared.owner != nil, ProjectDesk.shared.project(projectID) == nil { leaveProject(discard:true) }
        paintPill()
        showNewProject()
    }
    func showNewProject() {
        let hide = page != .projects || projectRoom != nil || projects.isEmpty
        if newProject.isHidden != hide { newProject.isHidden = hide }
    }
    func paintPill() {
        guard inProject, let projectID, let project = ProjectDesk.shared.project(projectID) else {
            projectPill.isHidden = true
            return
        }
        let errand = errandID.flatMap { id in project.errands.first { $0.id == id } }
        let side:CGFloat = 32
        let color = project.color
        let icon = glyph(project.icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:15,weight:.regular))?.withTintColor(color,renderingMode:.alwaysOriginal)
        projectPill.configuration?.image = UIGraphicsImageRenderer(size:CGSize(width:side,height:side)).image { _ in
            color.withAlphaComponent(0.16).setFill()
            UIBezierPath(ovalIn:CGRect(x:0,y:0,width:side,height:side)).fill()
            guard let icon, icon.size.width > 0, icon.size.height > 0 else { return }
            let scale = min(19 / icon.size.width,19 / icon.size.height)
            let size = CGSize(width:icon.size.width * scale,height:icon.size.height * scale)
            icon.draw(in:CGRect(x:(side - size.width) / 2,y:(side - size.height) / 2,width:size.width,height:size.height))
        }.withRenderingMode(.alwaysOriginal)
        projectPill.configuration?.attributedTitle = AttributedString(errand?.title ?? project.name,attributes:AttributeContainer([
            .font:UIFontMetrics(forTextStyle:.body).scaledFont(for:.face(ofSize:17,weight:.medium),maximumPointSize:24),.foregroundColor:TideTheme.ink.color]))
        projectPill.accessibilityLabel = errand?.title ?? project.name
        projectPill.isHidden = false
    }

    /// Reads the projects of this account, then runs `next`. Signs in first
    /// when `next` needs an account.
    func readyProjects(_ next:(()->Void)? = nil) {
        Task { [weak self] in
            do {
                let id = try await HybridRuntime.archiveID(ChatAPI()) { [weak self] in self?.workspace.noteAccount($0) }
                try ProjectDesk.shared.connect(id)
                try CrewDesk.shared.connect(id)
                self?.projects.markReady()
                next?()
            } catch let fault as ChatFault where fault.status == 401 {
                guard let self else { return }
                projects.markReady()
                guard let next, presentedViewController == nil else { return }
                let login = SignInController()
                login.modalPresentationStyle = .fullScreen
                login.finished = { [weak self] success in if success { self?.readyProjects(next) } }
                present(login,animated:true)
            } catch {
                self?.projects.markReady()
                if next != nil { self?.media.error(NativeWorkspace.readableError(error)) }
            }
        }
    }
    func showProjectSheet(_ project:Project? = nil) {
        guard ProjectDesk.shared.owner != nil else {
            readyProjects { [weak self] in self?.showProjectSheet(project) }
            return
        }
        guard presentedViewController == nil else { return }
        TouchFeedback.shared.play(.expand)
        if let project {
            weak var held:UIViewController?
            let page = SheetKit.host(ProjectSettings(project,close:{ held?.dismiss(animated:true) },leave:{ [weak self] work in
                held?.dismiss(animated:true) {
                    if self?.projectID == project.id { self?.leaveProject(discard:true) }
                    work()
                }
            }))
            held = page
            present(page,animated:true)
            return
        }
        let sheet = ProjectSheet(project)
        let card = popup(sheet)
        var made:Project?
        sheet.submit = { [weak self] draft,files in
            if let project { try ProjectDesk.shared.edit(project.id,to:draft,files:files) }
            else {
                let name = self?.workspace.accountName?.split(separator:" ").first.map(String.init)
                made = try ProjectDesk.shared.create(draft,files:files,greeting:name)
            }
        }
        sheet.close = { [weak self,weak card] in
            card?.dismiss(animated:true) {
                if let made { self?.openProject(made.id,first:made.goal.isEmpty ? nil : made.goal) }
            }
        }
        present(card,animated:true)
    }
    func makeRoom() -> NativeWorkspace {
        let room = NativeWorkspace(attachmentCache:attachmentCache)
        room.inlineHome = true
        room.onDestination = { [weak self] in self?.open($0) }
        room.dock.converse = { [weak self] in self?.startVoice() }
        return room
    }
    func openProject(_ id:UUID,first:String? = nil) {
        guard page == .projects, projectID != id else { return }
        if projectRoom != nil { leaveProject() }
        let thread:UUID
        do {
            thread = try ProjectDesk.shared.lead(of:id)
            try ProjectDesk.shared.update(id) { $0.unread = false }
        } catch { media.error(NativeWorkspace.readableError(error)); return }
        projects.leaveSearch()
        pages.push(view,keeping:[ribbon,lead])
        projectID = id
        ProjectDesk.shared.watching.insert(thread)
        if let room = resting.removeValue(forKey:id) {
            room.streamChanged = nil
            projectRoom = room
            room.view.isHidden = false
        } else {
            let room = makeRoom()
            room.project = id
            room.firstMessage = first
            room.openErrand = { [weak self] in self?.openErrand($0) }
            room.onClose = { [weak self] in self?.leaveProject(discard:true) }
            projectRoom = room
            mount(room)
            room.compactEntry = true
            room.open(.thread(thread.uuidString))
        }
        refreshProject()
    }
    func openErrand(_ id:UUID) {
        guard page == .projects, projectRoom != nil, let found = ProjectDesk.shared.errand(id), found.project.id == projectID else { return }
        closeErrand()
        projectRoom?.view.endEditing(true)
        pages.push(view,keeping:[ribbon,lead,tabActionButton])
        projectRoom?.speech.stop()
        projectRoom?.view.isHidden = true
        errandID = id
        ProjectDesk.shared.watching.insert(found.errand.thread)
        let room = makeRoom()
        room.onClose = { [weak self] in self?.stepBack() }
        errandRoom = room
        mount(room)
        room.compactEntry = true
        room.open(.thread(found.errand.thread.uuidString))
        refreshProject()
    }
    func closeErrand() {
        guard let room = errandRoom else { return }
        if let id = errandID, let found = ProjectDesk.shared.errand(id) { ProjectDesk.shared.watching.remove(found.errand.thread) }
        errandRoom = nil
        errandID = nil
        retire(room)
        projectRoom?.view.isHidden = false
        pages.trim(to:levels)
    }
    /// Back to the list. An answer that is still being written goes on.
    func leaveProject(discard:Bool = false) {
        closeErrand()
        guard let room = projectRoom, let id = projectID else { return }
        projectRoom = nil
        projectID = nil
        if let thread = ProjectDesk.shared.project(id)?.lead { ProjectDesk.shared.watching.remove(thread) }
        room.view.endEditing(true)
        if room.streamTask != nil, !discard {
            room.speech.stop()
            room.saveCurrentDraft()
            room.view.isHidden = true
            resting[id] = room
            room.streamChanged = { [weak self] working in
                guard !working else { return }
                // The room still saves its answer after this call.
                Task { [weak self] in
                    guard let self, let room = resting.removeValue(forKey:id) else { return }
                    retire(room)
                    try? ProjectDesk.shared.update(id) { $0.unread = true }
                }
            }
        } else { retire(room) }
        pages.trim(to:levels)
        refreshProject()
    }
    func retire(_ room:NativeWorkspace) {
        room.streamChanged = nil
        room.onClose = nil
        if room.composing || room.requestTask != nil { room.finishSession() }
        embeddedBottom.removeValue(forKey:ObjectIdentifier(room))?.isActive = false
        room.leaveContainer()
    }
    func dropProjects() {
        leaveProject(discard:true)
        resting.values.forEach(retire)
        resting = [:]
        ProjectDesk.shared.disconnect()
        CrewDesk.shared.disconnect()
        if page == .projects { readyProjects() }
    }
    func refreshProject() {
        guard page == .projects else { return }
        projects.view.isHidden = projectRoom != nil
        paintPill()
        showNewProject()
        updateTabAction()
        refreshDock()
        view.setNeedsLayout()
        UIAccessibility.post(notification:.screenChanged,argument:projectRoom == nil ? nil : projectPill)
    }
    func stepBack() {
        guard inProject, !pages.busy else { return }
        view.endEditing(true)
        pages.pop(view) { [weak self] in self?.closeLevel() }
    }
    /// Straight to the list, from the project or from one of its tasks.
    func stepOut() {
        guard inProject, !pages.busy else { return }
        if errandRoom != nil { closeErrand() }
        stepBack()
    }
    func closeLevel() {
        if errandRoom != nil { closeErrand(); refreshProject() } else { leaveProject() }
    }
    func showTasks() {
        guard let projectID, presentedViewController == nil else { return }
        let list = ProjectTasks(projectID)
        let card = popup(list)
        list.close = { [weak card] in card?.dismiss(animated:true) }
        list.openErrand = { [weak self,weak card] id in card?.dismiss(animated:true) { self?.openErrand(id) } }
        list.openChat = { [weak self,weak card] id in card?.dismiss(animated:true) { self?.open(.thread(id)) } }
        present(card,animated:true)
    }
}

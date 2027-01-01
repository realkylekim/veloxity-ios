import EventKit
import SwiftUI
import UIKit

/// Asks about a change right where the conversation is. One card at a time, above whatever is typed into, in chat, in a
/// call and with a companion alike.
@MainActor final class AgentStage {
    static let shared = AgentStage()
    private var showing:UIView?
    /// The computer and the browser lie on the app's window and raise themselves. The question has a window of its own, so nothing ever covers it.
    private var over:Over?
    private final class Over:UIWindow {
        /// A press on it leaves the app's window in charge, for the keyboard and for the next question.
        override var canBecomeKey:Bool { false }
        override func hitTest(_ point:CGPoint,with event:UIEvent?) -> UIView? {
            let hit = super.hitTest(point,with:event)
            return hit === self || hit === rootViewController?.view ? nil : hit
        }
    }
    private var turn:Task<Void,Never>?

    func ask(_ question:PersonalIntelligence.Question) async -> PersonalIntelligence.Answer {
        // Two tools never cover each other's question.
        while showing != nil { do { try await Task.sleep(for:.milliseconds(120)) } catch { return .no } }
        guard UIApplication.shared.applicationState == .active, let root = Self.top(), let home = root.viewIfLoaded?.window, let scene = home.windowScene else { return .no }
        let gate = Gate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { next in
                gate.next = next
                let answer:(PersonalIntelligence.Answer)->Void = { [weak self] value in
                    guard gate.finish(value) else { return }
                    TouchFeedback.shared.play(value == .no ? .detent : .confirm)
                    self?.leave()
                }
                enter(AgentCard(question:question,answer:answer),over:root,home,scene)
                if Task.isCancelled { answer(.no) }
            }
        } onCancel: { Task { @MainActor in if gate.finish(.no) { self.leave() } } }
    }
    private final class Gate:@unchecked Sendable {
        var next:CheckedContinuation<PersonalIntelligence.Answer,Never>?
        func finish(_ answer:PersonalIntelligence.Answer) -> Bool { guard let open = next else { return false }; next = nil; open.resume(returning:answer); return true }
    }
    private static func top() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.filter { $0.activationState == .foregroundActive }.flatMap(\.windows)
        var page = (windows.first(where:\.isKeyWindow) ?? windows.first { !$0.isHidden })?.rootViewController
        while let next = page?.presentedViewController, !next.isBeingDismissed { page = next }
        return page
    }
    /// Clear of whatever is typed into, so nothing lies under the question.
    private static func floor(_ page:UIView) -> CGFloat {
        func find(_ view:UIView) -> UIView? {
            guard !view.isHidden, view.alpha > 0.01 else { return nil }
            if view is GlassInput { return view }
            for child in view.subviews.reversed() { if let found = find(child) { return found } }
            return nil
        }
        guard let input = find(page) else { return 84 }
        let bottom = page.keyboardLayoutGuide.layoutFrame.minY
        let docked = ComputerStage.shared.room + BrowserStage.shared.room
        return min(260,max(16,bottom - input.convert(input.bounds,to:page).minY + 10)) + docked
    }
    private func enter(_ card:AgentCard,over below:UIViewController,_ home:UIWindow,_ scene:UIWindowScene) {
        let floor = ComputerStage.shared.turns ? 24 : Self.floor(below.view), page = UIViewController()
        let over = Over(windowScene:scene); over.frame = home.frame; over.windowLevel = .normal + 1; over.backgroundColor = .clear; over.tintColor = home.tintColor
        over.overrideUserInterfaceStyle = home.overrideUserInterfaceStyle; over.traitOverrides.layoutDirection = home.traitCollection.layoutDirection
        page.view.backgroundColor = .clear; over.rootViewController = page; over.isHidden = false; self.over = over
        let host = UIHostingController(rootView:card)
        host.view.backgroundColor = .clear
        host.sizingOptions = .intrinsicContentSize
        host.safeAreaRegions = []
        let view = host.view!
        page.addChild(host)
        view.translatesAutoresizingMaskIntoConstraints = false
        page.view.addSubview(view)
        host.didMove(toParent:page)
        let wide = view.widthAnchor.constraint(equalTo:page.view.widthAnchor,constant:-24)
        wide.priority = .init(999)
        // A long question may lie over the computer rather than leave the screen.
        let rest = view.bottomAnchor.constraint(equalTo:page.view.keyboardLayoutGuide.topAnchor,constant:-floor); rest.priority = .init(998)
        view.bottomAnchor.constraint(lessThanOrEqualTo:page.view.keyboardLayoutGuide.topAnchor,constant:-12).isActive = true
        NSLayoutConstraint.activate([view.centerXAnchor.constraint(equalTo:page.view.centerXAnchor),wide,view.widthAnchor.constraint(lessThanOrEqualToConstant:460),
                                     view.topAnchor.constraint(greaterThanOrEqualTo:page.view.safeAreaLayoutGuide.topAnchor,constant:12),
                                     rest])
        showing = view
        page.view.layoutIfNeeded()
        let still = UIAccessibility.isReduceMotionEnabled
        view.alpha = 0
        if !still { view.transform = CGAffineTransform(translationX:0,y:36).scaledBy(x:0.94,y:0.94) }
        UIView.animate(withDuration:still ? 0.2 : 0.46,delay:0,usingSpringWithDamping:0.82,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState]) { view.alpha = 1; view.transform = .identity }
        TouchFeedback.shared.play(.detent)
        UIAccessibility.post(notification:.screenChanged,argument:view)
    }
    private func leave() {
        guard let view = showing else { return }
        showing = nil
        let over = over; self.over = nil
        UIView.animate(withDuration:0.2,delay:0,options:[.beginFromCurrentState]) {
            view.alpha = 0
            if !UIAccessibility.isReduceMotionEnabled { view.transform = CGAffineTransform(translationX:0,y:14).scaledBy(x:0.97,y:0.97) }
        } completion:{ _ in over?.isHidden = true; over?.rootViewController = nil }
    }
}

struct AgentCard:View {
    let question:PersonalIntelligence.Question
    let answer:(PersonalIntelligence.Answer)->Void
    @State private var open = false
    // The buttons sit 12 points in, so their corners are 12 less than the card's.
    private let corner:CGFloat = 32, inset:CGFloat = 12

    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            switch question {
            case .change(let preview): change(preview)
            case .send(let note): send(note)
            }
        }
        .padding(inset).frame(maxWidth:.infinity,alignment:.leading)
        .modifier(GlassShape(shape:RoundedRectangle(cornerRadius:corner,style:.continuous)))
        .foregroundStyle(SheetKit.ink)
        .accessibilityElement(children:.contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { answer(.no) }
    }

    @ViewBuilder private func change(_ preview:AgentPreview) -> some View {
        heading(preview.title)
        if !preview.lines.isEmpty {
            list(preview.lines.count > 5) {
                ForEach(Array(preview.lines.enumerated()),id:\.offset) { _,line in
                    HStack(alignment:.firstTextBaseline,spacing:12) {
                        if line.icon.isEmpty { Color.clear.frame(width:20,height:1) } else { Mark(name:line.icon,size:18).foregroundStyle(preview.destructive ? .red : SheetKit.soft).frame(width:20).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 } }
                        VStack(alignment:.leading,spacing:2) {
                            Text(line.text).font(.face(.body)).fixedSize(horizontal:false,vertical:true)
                            if !line.detail.isEmpty { Text(line.detail).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).fixedSize(horizontal:false,vertical:true) }
                        }
                    }
                    .accessibilityElement(children:.combine)
                }
            }
        }
        if !preview.caution.isEmpty { Text(preview.caution).font(.face(.subheadline)).foregroundStyle(preview.destructive ? .red : SheetKit.soft).padding(.horizontal,8).fixedSize(horizontal:false,vertical:true) }
        VStack(spacing:8) {
            HStack(spacing:8) {
                button(words("Not now"),nil) { answer(.no) }
                button(preview.confirm,preview.destructive ? .red : SheetKit.tint) { answer(.yes) }
            }
            if let always = preview.always { button(always,nil) { answer(.always) } }
        }
    }

    @ViewBuilder private func send(_ note:PersonalIntelligence.Disclosure) -> some View {
        heading(L10n.format("Send this to %@?",table:.personal,note.service))
        VStack(alignment:.leading,spacing:6) {
            Text(note.sources.map { $0.0.title + ($0.1 > 1 ? " (" + L10n.number($0.1) + ")" : "") }.joined(separator:", ")).font(.face(.body))
            Text(words("It is used to answer what you just asked. It leaves this device.")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).fixedSize(horizontal:false,vertical:true)
        }
        .padding(.horizontal,8)
        Button { withAnimation(.snappy(duration:0.26)) { open.toggle() } } label:{
            HStack { Text(words("What will be sent")).font(.face(.subheadline)); Spacer(); Mark(name:"chevron.down",size:15).rotationEffect(.degrees(open ? 180 : 0)) }
                .padding(.horizontal,8).frame(minHeight:44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityValue(open ? words("Shown") : words("Hidden"))
        if open {
            ScrollView { Text(note.sample).font(.face(.footnote)).foregroundStyle(SheetKit.soft).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(12) }
                .frame(maxHeight:180).background(SheetKit.ink.opacity(0.05),in:RoundedRectangle(cornerRadius:corner - inset,style:.continuous))
        }
        VStack(spacing:8) {
            button(words("Send this time"),SheetKit.tint) { answer(.yes) }
            HStack(spacing:8) {
                button(words("Don’t send"),nil) { answer(.no) }
                button(words("Always allow"),nil) { answer(.always) }
            }
        }
    }

    private func heading(_ text:String) -> some View {
        Text(text).font(.face(.headline)).padding(.horizontal,8).padding(.top,8).fixedSize(horizontal:false,vertical:true).accessibilityAddTraits(.isHeader)
    }
    @ViewBuilder private func list<V:View>(_ long:Bool,@ViewBuilder _ rows:()->V) -> some View {
        let stack = VStack(alignment:.leading,spacing:12) { rows() }.padding(.horizontal,8).frame(maxWidth:.infinity,alignment:.leading)
        if long { ScrollView { stack }.frame(maxHeight:260).scrollBounceBehavior(.basedOnSize) } else { stack }
    }
    private func button(_ title:String,_ fill:Color?,_ action:@escaping ()->Void) -> some View {
        Button(action:action) {
            Text(title).font(.face(.body)).fontWeight(fill == nil ? .regular : .semibold).lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.center)
                .foregroundStyle(fill == nil ? SheetKit.ink : fill == .red ? .white : SheetKit.onTint)
                .padding(.horizontal,12).frame(maxWidth:.infinity,minHeight:48)
                .background(fill ?? SheetKit.ink.opacity(0.07),in:RoundedRectangle(cornerRadius:corner - inset,style:.continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(AgentPress())
    }
}
private struct AgentPress:ButtonStyle {
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.97 : 1).opacity(configuration.isPressed ? 0.82 : 1).animation(.snappy(duration:0.18),value:configuration.isPressed)
    }
}

extension PersonalSource {
    var title:String {
        switch self {
        case .photos: words("Photos")
        case .calendar: words("Calendar")
        case .reminders: words("Reminders")
        case .contacts: words("Contacts")
        case .health: words("Health")
        case .location: words("Location")
        case .motion: words("Motion")
        case .weather: words("Weather")
        case .maps: words("Maps")
        case .documents: words("Files")
        case .music: words("Music")
        case .home: words("Home")
        case .notifications: words("Notifications")
        case .memory: words("Memory")
        }
    }
    var icon:String {
        switch self {
        case .photos: "photo.on.rectangle"
        case .calendar: "calendar"
        case .reminders: "checklist"
        case .contacts: "person.2"
        case .health: "heart"
        case .location: "location"
        case .motion: "figure.walk"
        case .weather: "cloud.sun"
        case .maps: "map"
        case .documents: "folder"
        case .music: "music.note"
        case .home: "house"
        case .notifications: "bell"
        case .memory: "bookmark"
        }
    }
}

/// Joins the personal data system to the app once, at launch.
@MainActor enum AgentWiring {
    static func start() {
        let person = PersonalIntelligence.shared
        person.ask = { await AgentStage.shared.ask($0) }
        BrowserAgent.shared.ask = { preview,_ in await AgentStage.shared.ask(.change(preview)) }
        BrowserStage.shared.start()
        ComputerStage.shared.start()
        PreviewStage.shared.start()
        // Pictures take the same way out as pages do.
        PictureStore.route = { BrowserSettings.load().throughTor ? try await TorLink.shared.session(for:"pictures") : try await NetGate.shared.session() }
        MapCard.waits = { BrowserSettings.load().throughTor }
        Task(priority:.utility) { try? await Task.sleep(for:.seconds(12)); await KnowledgeIndex.shared.resume() }
        ProactiveEngine.shared.dress = { DeviceDotNotice.content($0) }
        person.journal = { title,facts,key in
            guard HybridRuntime.requiresDevice || !DotJournalIdentityContext.personal().isCloudDot else { return }
            _ = try? await DotJournalPipeline.shared.ingestAutonomousWake(dotId:DotJournalIdentityContext.personal().dotId,wakeId:key,reason:words("ahead." + title),outcome:facts.joined(separator:" "),identity:.personal())
        }
        PersonalIndexer.register()
        NotificationCenter.default.addObserver(forName:.EKEventStoreChanged,object:nil,queue:.main) { _ in
            MainActor.assumeIsolated {
                guard PersonalSettings.load().on else { return }
                Task { await PersonalIndexer.shared.sync(.calendar); await PersonalIndexer.shared.sync(.reminders); await ProactiveEngine.shared.look() }
            }
        }
    }
    static func active() {
        guard PersonalIntelligence.shared.settings.on else { return }
        Task {
            // The first moments belong to the person.
            try? await Task.sleep(for:.seconds(4))
            await PersonalIntelligence.shared.refresh()
            PersonalIndexer.shared.start()
            await ProactiveEngine.shared.look()
        }
    }
}

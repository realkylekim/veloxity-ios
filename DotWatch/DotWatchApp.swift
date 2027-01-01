import SwiftUI
import AVFoundation
import WatchConnectivity
import WatchKit

@main
struct DotWatchApp:App {
    @StateObject private var link = PairedPhone()
    @Environment(\.scenePhase) private var phase
    var body:some Scene {
        WindowGroup {
            TaskBoard()
                .id(link.generation)
                .environmentObject(link)
                .onChange(of:phase,initial:true) { _,new in
                    if new == .active { link.activate() }
                    if new == .background { link.clear() }
                }
                .privacySensitive()
        }
    }
}


func reason(_ code:String) -> String {
    switch code {
    case "speech": return L10n.string("settings.dot_watch_app.open_voice_on_iphone_and", table: .settings)
    case "silent": return L10n.string("settings.dot_watch_app.no_words_recognized_try_again", table: .settings)
    case "denied": return L10n.string("settings.dot_watch_app.check_access_on_iphone", table: .settings)
    case "login": return L10n.string("settings.dot_watch_app.sign_in_on_iphone", table: .settings)
    case "failed": return L10n.string("settings.dot_watch_app.task_failed_check_dot_studio", table: .settings)
    case "cancelled": return L10n.string("settings.dot_watch_app.task_stopped", table: .settings)
    case "missing": return L10n.string("settings.dot_watch_app.message_unavailable", table: .settings)
    case "invalid": return L10n.string("settings.dot_watch_app.check_your_dot_and_command", table: .settings)
    case "pending": return L10n.string("settings.dot_watch_app.no_reply_yet", table: .settings)
    default: return L10n.string("settings.dot_watch_app.check_your_iphone_connection", table: .settings)
    }
}

private func stepLabel(_ count:Int) -> String {
    L10n.format("settings.watch.steps_count", table: .settings, count)
}

private func status(_ code:String) -> String {
    switch code {
    case "running": return L10n.string("settings.dot_watch_app.working", table: .settings)
    case "queued": return L10n.string("settings.dot_watch_app.queued", table: .settings)
    case "failed": return L10n.string("settings.dot_watch_app.failed", table: .settings)
    case "paused": return L10n.string("settings.dot_watch_app.paused", table: .settings)
    case "cancelled": return L10n.string("settings.dot_watch_app.stopped", table: .settings)
    default: return L10n.string("settings.dot_watch_app.reply", table: .settings)
    }
}

final class PairedPhone:NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var inbox:WristReply?
    @Published private(set) var error:String?
    @Published private(set) var busy = false
    @Published private(set) var today: OxygenDaySnapshot?
    let images = NSCache<NSString,UIImage>()
    private let previews = NSCache<NSString,UIImage>()
    override init() {
        super.init()
        images.countLimit = 8
        previews.countLimit = 24
    }

    @MainActor func thumbnail(_ dot: WristDot) -> UIImage? {
        let key = dot.id as NSString
        if let image = previews.object(forKey:key) { return image }
        guard let data = dot.portrait, let image = UIImage(data:data) else { return nil }
        previews.setObject(image,forKey:key)
        return image
    }
    var healthVisible = false
    @Published private(set) var logging = false
    @Published private(set) var healthStatus: String?
    @Published private(set) var generation = UUID()

    private var activating = false
    @MainActor func activate() {
        guard !activating else { return }
        let session = WCSession.default
        session.delegate = self
        if session.activationState == .activated { refresh() }
        else {
            activating = true
            session.activate()
            Task {
                try? await Task.sleep(for:.seconds(6))
                if activating {
                    activating = false
                    self.error = "link"
                }
            }
        }
    }
    func session(_ session:WCSession,activationDidCompleteWith activationState:WCSessionActivationState,error:Error?) {
        Task { @MainActor in self.activating = false; self.refresh() }
    }
    func sessionReachabilityDidChange(_ session:WCSession) {
        if session.isReachable { Task { @MainActor in self.refresh() } }
    }
    @MainActor func clear() {
        generation = UUID()
        busy = false
        images.removeAllObjects()
        previews.removeAllObjects()
        MessageMarkdown.clearCache()
        inbox = nil
        tasks = nil
        deskError = nil
        error = nil
        today = nil
        healthStatus = nil
    }

    var dotsVisible = false
    @Published private(set) var tasks:[WristTask]?
    @Published private(set) var held = false
    @Published private(set) var deskError:String?

    @MainActor func refreshDesk() async {
        let token = generation
        let reply = await request(.desk)
        guard token == generation, !Task.isCancelled else { return }
        take(reply)
    }
    @MainActor func take(_ reply:WristReply) {
        deskError = reply.error
        guard let list = reply.tasks else { return }
        // Something finished while the board was open.
        if let tasks, list.contains(where:{ new in new.state == "done" && tasks.contains { $0.id == new.id && $0.isOpen } }) {
            WKInterfaceDevice.current().play(.success)
        }
        tasks = list
        held = reply.held == true
    }

    @MainActor func refresh() {
        if healthVisible { refreshHealth() }
        Task { await refreshDesk() }
        guard dotsVisible, !busy else { return }
        busy = true
        let token = generation
        Task {
            let result = await request(.inbox)
            guard token == generation else { return }
            busy = false
            if let issue = result.error, ["denied", "login"].contains(issue) {
                images.removeAllObjects()
                previews.removeAllObjects()
            }
            error = result.error
            if result.error == nil { inbox = result }
            else { inbox = nil; MessageMarkdown.clearCache() }
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        let data = context[WatchCommand.snapshot] as? Data
        Task { @MainActor in self.applyHealth(data) }
    }

    @MainActor private func applyHealth(_ data: Data?) {
        guard let data, let value = try? JSONDecoder().decode(OxygenDaySnapshot.self, from: data),
              value.day == OxygenDay.identifier(), value.updatedAt >= (today?.updatedAt ?? .distantPast) else { return }
        today = value
        healthStatus = nil
    }

    @MainActor func refreshHealth() {
        let link = WCSession.default
        guard link.activationState == .activated else {
            healthStatus = reason("link")
            return
        }
        if today?.day != OxygenDay.identifier() { today = nil }
        applyHealth(link.receivedApplicationContext[WatchCommand.snapshot] as? Data)
        guard link.isReachable else {
            healthStatus = reason("link")
            return
        }
        let token = generation
        link.sendMessage([WatchCommand.action: WatchCommand.refresh]) { reply in
            let data = reply[WatchCommand.snapshot] as? Data
            Task { @MainActor in
                guard token == self.generation else { return }
                self.applyHealth(data)
                if self.today == nil { self.healthStatus = reason("link") }
            }
        } errorHandler: { _ in
            Task { @MainActor in
                if token == self.generation, self.today == nil { self.healthStatus = reason("link") }
            }
        }
    }

    @MainActor func logWater() {
        guard !logging else { return }
        let link = WCSession.default
        let sip = WaterSip(id: UUID(), milliliters: WatchCommand.defaultMilliliters, timestamp: .now)
        guard link.activationState == .activated, let data = try? JSONEncoder().encode(sip) else {
            healthStatus = reason("link")
            return
        }
        let message: [String: Any] = [WatchCommand.action: WatchCommand.logWater, WatchCommand.sip: data]
        let queue = {
            link.transferUserInfo(message)
            self.healthStatus = L10n.string("settings.dot_watch_app.waiting_to_sync", table: .settings)
            self.logging = false
        }
        guard link.isReachable else { queue(); return }
        logging = true
        link.sendMessage(message) { reply in
            let data = reply[WatchCommand.snapshot] as? Data
            Task { @MainActor in
                self.logging = false
                guard let data else { self.healthStatus = reason("link"); return }
                self.applyHealth(data)
                WKInterfaceDevice.current().play(.success)
            }
        } errorHandler: { _ in
            Task { @MainActor in queue() }
        }
    }

    func request(_ action:WristRequest) async -> WristReply {
        let link = WCSession.default
        guard link.activationState == .activated,link.isReachable,let data = try? action.encoded()
        else { return .init(error:"link") }
        return await withCheckedContinuation { continuation in
            link.sendMessageData(data,replyHandler:{ response in
                let reply = try? JSONDecoder().decode(WristReply.self,from:response)
                continuation.resume(returning:reply ?? .init(error:"invalid"))
            },errorHandler:{ _ in continuation.resume(returning:.init(error:"link")) })
        }
    }
}

struct WatchHealthToday: View {
    @EnvironmentObject private var phone: PairedPhone
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isLuminanceReduced) private var dim

    var body: some View {
        ScrollView {
            VStack(spacing:14) {
                if let day = phone.today {
                    let progress = min(1, Double(day.waterMilliliters) / Double(max(1,day.waterGoalMilliliters)))
                    ZStack {
                        Circle().stroke(Color.cyan.opacity(0.13),lineWidth:7)
                        Circle().trim(from:0,to:progress)
                            .stroke(AngularGradient(colors:[.blue,.cyan,.mint],center:.center), style:.init(lineWidth:7,lineCap:.round))
                            .rotationEffect(.degrees(-90))
                        VStack(spacing:0) {
                            Image(icon:"drop.fill").foregroundStyle(.cyan.gradient).font(.caption)
                            Text(day.waterMilliliters.formatted()).font(.system(.title2,design:.rounded,weight:.bold))
                                .monospacedDigit().contentTransition(.numericText())
                            Text("/ \(day.waterGoalMilliliters) ml").font(.caption2).foregroundStyle(.secondary)
                        }.padding(10).minimumScaleFactor(0.65)
                    }
                    .frame(width:106,height:106).padding(.top,6)
                    .animation(reduced || dim ? nil : .smooth(duration:0.36),value:progress)
                    .accessibilityElement(children:.ignore)
                    .accessibilityLabel(L10n.string("accessibility.dot_watch_app.water", table: .accessibility))
                    .accessibilityValue("\(day.waterMilliliters) / \(day.waterGoalMilliliters) ml")
                    Button(action:phone.logWater) {
                        HStack {
                            if phone.logging { ProgressView() }
                            else { Label(L10n.string("settings.dot_watch_app.log_250_ml", table: .settings),icon:"plus").font(.headline) }
                        }.frame(maxWidth:.infinity,minHeight:40)
                    }.buttonStyle(WristAction()).disabled(phone.logging)
                    VStack(alignment:.leading,spacing:9) {
                        Label("\(day.calories.formatted()) kcal",icon:"flame.fill")
                            .foregroundStyle(.orange)
                        if day.calorieGoal > 0 {
                            ProgressView(value:min(Double(day.calories)/Double(day.calorieGoal),1)).tint(.orange)
                                .accessibilityLabel(L10n.string("accessibility.dot_watch_app.energy_goal", table: .accessibility))
                        }
                        Label("\(day.nextMealTitle) · \(day.nextMealClock)",icon:"fork.knife")
                            .foregroundStyle(.secondary)
                    }.font(.footnote).frame(maxWidth:.infinity,alignment:.leading)
                } else if phone.healthStatus == nil { ProgressView() }
                if let status = phone.healthStatus {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                    Button(action:phone.activate) { Label(L10n.string("settings.dot_watch_app.refresh", table: .settings), icon:"arrow.clockwise") }
                }
            }
        }
        .contentMargins(.horizontal,12,for:.scrollContent)
        .navigationTitle(L10n.string("settings.dot_watch_app.health", table: .settings))
        .containerBackground(.black,for:.navigation)
        .onAppear { phone.healthVisible = true; phone.refreshHealth() }
        .onDisappear { phone.healthVisible = false }
    }
}

private enum Pulse {
    static func tint(_ state:String?) -> Color {
        switch state {
        case "running": return .cyan
        case "completed": return .mint
        case "queued": return .blue
        case "paused": return .orange
        case "failed": return .red
        default: return .secondary
        }
    }
    static func label(_ message:WristMessage?) -> String {
        guard let message else { return L10n.string("settings.dot_watch_app.no_activity", table: .settings) }
        return message.status == "completed" ? L10n.string("settings.dot_watch_app.completed", table: .settings) : status(message.status)
    }
    static func changed(_ old:String?, _ new:String?) {
        guard old != nil, old != new, let new else { return }
        switch new {
        case "completed": WKInterfaceDevice.current().play(.success)
        case "failed": WKInterfaceDevice.current().play(.failure)
        case "paused", "cancelled": WKInterfaceDevice.current().play(.stop)
        case "running": WKInterfaceDevice.current().play(.start)
        default: break
        }
    }
}

struct Inbox:View {
    @EnvironmentObject var phone:PairedPhone
    @State private var selection:String?
    @State private var options = false

    var body:some View {
            ZStack {
                if let inbox = phone.inbox, !inbox.dots.isEmpty {
                    CrownWheel(dots:inbox.dots, messages:inbox.messages, selection:$selection)
                } else if phone.busy || phone.inbox == nil && phone.error == nil {
                    ProgressView()
                } else {
                    ScrollView {
                        VStack(spacing:10) {
                            Image(icon:phone.error == nil ? "person.2":"iphone.slash")
                                .font(.title2).foregroundStyle(.secondary)
                            Text(phone.error.map(reason) ?? L10n.string("settings.dot_watch_app.create_a_dot_in_dot", table: .settings))
                                .font(.footnote).multilineTextAlignment(.center)
                            Button { phone.activate() } label: {
                                Label(L10n.string("settings.dot_watch_app.retry", table: .settings),icon:"arrow.clockwise")
                            }
                        }.padding(12)
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement:.topBarTrailing) {
                    Button { options = true } label: {
                        Image(icon:"ellipsis").accessibilityLabel(L10n.string("accessibility.dot_watch_app.options", table: .accessibility))
                    }
                }
            }
            .sheet(isPresented:$options) {
                NavigationStack {
                    ScrollView {
                        VStack(spacing:10) {
                            if phone.inbox?.messages.contains(where:{ $0.dot == "local" }) == true {
                                NavigationLink { Mailbox(id:"local") } label: {
                                    Label(L10n.string("settings.dot_watch_app.dot_replies", table: .settings),icon:"bubble.left.and.text.bubble.right")
                                }
                            }
                            Button { phone.refresh(); options = false } label:{
                                Label(L10n.string("settings.dot_watch_app.refresh", table: .settings),icon:"arrow.clockwise")
                            }.disabled(phone.busy)
                        }
                    }.navigationTitle("Dots").containerBackground(.black,for:.navigation)
                }
            }
            .navigationDestination(item:$selection) { Mailbox(id:$0) }
            .navigationTitle("Dots")
            .onAppear { phone.dotsVisible = true; phone.refresh() }
            .onDisappear { phone.dotsVisible = false }
    }
}

private struct CrownWheel:View {
    let dots:[WristDot]
    let messages:[WristMessage]
    @Binding var selection:String?
    @State private var position = 0.0
    @State private var origin:Double?
    @State private var velocity = 0.0
    @State private var lastClick = Date.distantPast
    @State private var anchorID:String?
    @State private var crownSpeed = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isLuminanceReduced) private var dim
    @Environment(\.scenePhase) private var scene
    @FocusState private var focused:Bool

    private func item(_ index:Int) -> WristDot {
        dots[((index % dots.count) + dots.count) % dots.count]
    }
    // The unbounded Crown binding reports travel in points. One quarter-turn
    // should traverse about one portrait, not dozens of array indices.
    private var crownTravel: Binding<Double> {
        let pitch = Double(WKInterfaceDevice.current().screenBounds.height) * 0.235
        return Binding(get: { position * pitch }, set: { value in
            guard dots.count > 1, value.isFinite, pitch > 0 else { return }
            position = value / pitch
        })
    }

    private var nearest:Int { dots.count == 1 ? 0 : Int(position.rounded()) }
    private func settle(_ value:Double) {
        let speed = max(crownSpeed, min(1, abs(velocity)))
        withAnimation(reduced ? nil : .spring(duration:0.26, bounce:0.10 + speed * 0.06)) {
            position = value.rounded()
            velocity = 0
            crownSpeed = 0
        }
        origin = nil
    }
    private func open(_ index:Int) {
        if nearest == index { settle(Double(index)); selection = item(index).id }
        else { settle(Double(index)) }
    }

    var body:some View {
        GeometryReader { proxy in
            let size = proxy.size
            let spacing = Double(size.height) * 0.397
            let active = item(nearest)
            let latest = messages.first { $0.dot == active.id }
            let distance = reduced || dim || dots.count == 1 ? Double(nearest) : position
            let range = dots.count > 1 && !dim ? (nearest-2)...(nearest+2) : nearest...nearest
            ZStack {
                ForEach(range, id:\.self) { index in
                    let delta = Double(index) - distance
                    let dot = item(index)
                    let selected = index == nearest
                    let depth = min(1,abs(delta))
                    let diameter = min(size.width * 0.48, size.height * 0.35)
                    let fade = max(0,1 - max(0,abs(delta)-1)*2)
                    Button { open(index) } label: {
                        DotFace(dot:dot, state:messages.first { $0.dot == dot.id }?.status,
                                active:selected && origin == nil && !dim && selection == nil)
                            .frame(width:diameter,height:diameter)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .scaleEffect(1 - 0.51 * depth)
                    .rotation3DEffect(.degrees(reduced ? 0 : -delta * 32),axis:(x:1,y:0,z:0), perspective:0.55)
                    .blur(radius:reduced ? 0 : depth * (1.05 + max(crownSpeed,min(1,abs(velocity))) * 0.45))
                    .opacity((1 - depth * 0.42) * fade)
                    .position(x:size.width / 2, y:size.height * 0.410 + delta * spacing + size.height * 0.084 * depth)
                    .zIndex(2 - abs(delta))
                    .allowsHitTesting(fade > 0.5)
                    .accessibilityLabel(dot.name)
                    .accessibilityIdentifier(selected ? "dot.center" : "dot.neighbor")
                    .accessibilityHidden(!selected)
                    .accessibilityHint(L10n.string("accessibility.dot_watch_app.open_dot", table: .accessibility))
                    .accessibilityValue(active.enabled ? Pulse.label(latest) : L10n.string("accessibility.dot_watch_app.disabled", table: .accessibility))
                    .accessibilityAdjustableAction { direction in
                        if dots.count > 1 { settle(Double(nearest + (direction == .increment ? 1 : -1))) }
                    }
                }
                VStack(spacing:2) {
                    Text(active.name)
                        .font(.system(.title3,design:.rounded,weight:.bold))
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .contentTransition(.interpolate)
                    if !dim {
                        HStack(spacing:4) {
                            Circle().fill(Pulse.tint(latest?.status)).frame(width:5,height:5)
                            Text(active.enabled ? Pulse.label(latest) : L10n.string("settings.dot_watch_app.disabled", table: .settings))
                                .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width:size.width * 0.88, height:size.height * 0.194)
                .minimumScaleFactor(0.58)
                .opacity(max(0,1 - abs(distance - Double(nearest)) * 7.5))
                .position(x:size.width/2,y:size.height * 0.675)
                .zIndex(4).allowsHitTesting(false).accessibilityHidden(true)
            }
            .frame(width:size.width,height:size.height)
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance:5).onChanged { drag in
                guard dots.count > 1, abs(drag.translation.height) >= abs(drag.translation.width) else { return }
                if origin == nil { origin = position }
                velocity = -drag.velocity.height / max(1,spacing * 8)
                position = (origin ?? position) - drag.translation.height / max(1,spacing)
            }.onEnded { drag in
                guard origin != nil else { return }
                let coast = (drag.translation.height - drag.predictedEndTranslation.height) / max(1,spacing)
                settle(position + (reduced ? 0 : min(0.85,max(-0.85,coast * 0.36))))
            })
        }
        .ignoresSafeArea()
        .focusable()
        .focused($focused)
        .digitalCrownRotation(crownTravel, onChange:{ event in
            crownSpeed = min(1,abs(event.velocity))
        }, onIdle:{ settle(dots.count > 1 ? position : 0) })
        .onAppear { focused = true; anchorID = item(nearest).id }
        .onChange(of:scene) { _,phase in
            if phase == .active && selection == nil { focused = true }
            else { origin = nil; position = Double(nearest) }
        }
        .onChange(of:dots.map(\.id)) { _,ids in
            if let anchorID, let index = ids.firstIndex(of:anchorID) { position = Double(index) }
            else { position = 0; anchorID = ids.first }
        }
        .onChange(of:nearest) { _,index in
            anchorID = item(index).id
            guard dots.count > 1, !dim, scene == .active, Date().timeIntervalSince(lastClick) > 0.075 else { return }
            lastClick = Date()
            WKInterfaceDevice.current().play(.click)
        }
    }
}

private struct DotFace:View {
    let dot:WristDot
    let state:String?
    let active:Bool
    @EnvironmentObject var phone:PairedPhone
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isLuminanceReduced) private var dim
    @Environment(\.scenePhase) private var scene
    @State private var visible = false
    private var animate:Bool { active && visible && scene == .active && !dim && !reduced }

    var body:some View {
        let image = phone.images.object(forKey:dot.id as NSString) ?? phone.thumbnail(dot)
        let running = state == "running" || state == "queued"
        ZStack {
            if active && !dim {
                Circle().fill(Pulse.tint(state).opacity(0.22)).blur(radius:17).scaleEffect(1.18)
            }
            Group {
                if let image { Image(uiImage:image).resizable().interpolation(.high).scaledToFit() }
                else {
                    ZStack {
                        Circle().fill(.indigo.gradient)
                        Text(String(dot.name.prefix(1))).font(.title2.bold())
                    }
                }
            }
            .phaseAnimator(animate ? [false,true] : [false]) { face, up in
                face.offset(y:up ? (running ? -3 : -1.6) : 0)
                    .rotationEffect(.degrees(up ? (running ? 3 : 1.1) : 0))
            } animation:{ _ in .smooth(duration:running ? 0.75 : 2.2) }
        }
        .onAppear { visible = true }.onDisappear { visible = false }
        .task(id:active && !dim && scene == .active ? dot.id : nil) {
            guard active, !dim, scene == .active, phone.images.object(forKey:dot.id as NSString) == nil else { return }
            do { try await Task.sleep(for:.milliseconds(260)) } catch { return }
            let reply = await phone.request(.portrait(dot.id))
            guard !Task.isCancelled, let result = reply.dots.first, result.id == dot.id,
                  let data = result.portrait, let image = UIImage(data:data) else { return }
            phone.images.setObject(image,forKey:dot.id as NSString)
            phone.objectWillChange.send()
        }
    }
}

private struct Spoken:Identifiable {
    let id = UUID()
    let text:String
}

private struct Mailbox:View {
    let id:String
    @EnvironmentObject var phone:PairedPhone
    @Environment(\.scenePhase) private var phase
    @Environment(\.isLuminanceReduced) private var dim
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var dictating = false
    @State private var selected: WristMessage?
    @State private var trace:[WristEvent] = []
    @State private var traceID:String?
    @State private var active = false
    private var dot:WristDot? { phone.inbox?.dots.first { $0.id == id } }
    private var messages:[WristMessage] { phone.inbox?.messages.filter { $0.dot == id } ?? [] }
    private var latest:WristMessage? {
        messages.first { $0.status == "running" || $0.status == "queued" } ?? messages.first
    }
    private var live:Bool { active && phase == .active && !dim && !dictating && selected == nil }
    private var traceKey:String? { live && id != "local" ? latest?.id : nil }

    var body:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:14) {
                if let dot {
                    HStack(spacing:9) {
                        DotFace(dot:dot,state:latest?.status,active:live)
                            .frame(width:48,height:48).accessibilityHidden(true)
                        VStack(alignment:.leading,spacing:2) {
                            Text(dot.name).font(.system(.headline,design:.rounded,weight:.bold))
                                .lineLimit(2).minimumScaleFactor(0.75)
                            Text(dot.enabled ? Pulse.label(latest) : L10n.string("settings.dot_watch_app.disabled", table: .settings))
                                .font(.caption2.weight(.medium)).foregroundStyle(Pulse.tint(latest?.status))
                            if let steps = latest?.steps, steps > 0 {
                                Text(stepLabel(steps))
                                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                    .contentTransition(.numericText())
                            }
                        }
                    }
                    if dot.enabled {
                        Button { dictating = true } label:{
                            HStack(spacing:7) {
                                Image(icon:"waveform").symbolRenderingMode(.hierarchical)
                                Text(L10n.string("settings.dot_watch_app.dictate", table: .settings)).font(.headline)
                            }.frame(maxWidth:.infinity,minHeight:42).contentShape(Capsule())
                        }
                        .buttonStyle(WristAction())
                    }
                }
                if let message = latest, traceID == message.id, let discovery = trace.last(where:{$0.text != nil})?.text {
                    Button { selected = message } label: {
                        VStack(alignment:.leading,spacing:5) {
                            Label(L10n.string("settings.dot_watch_app.discovery", table: .settings),icon:"sparkle.magnifyingglass")
                                .font(.caption2.bold()).foregroundStyle(.cyan)
                            Text(MessageMarkdown.render(discovery)).font(.footnote).lineLimit(3)
                        }
                    }.buttonStyle(.plain)
                }
                if !messages.isEmpty {
                    Text(L10n.string("settings.dot_watch_app.activity", table: .settings)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(messages) { message in
                        Button { selected = message } label:{
                            HStack(alignment:.top,spacing:8) {
                                VStack(spacing:5) {
                                    Circle().fill(Pulse.tint(message.status)).frame(width:7,height:7)
                                        .padding(.top,5)
                                    if message.id != messages.last?.id {
                                        Capsule().fill(.white.opacity(0.16)).frame(width:1)
                                    }
                                }
                                VStack(alignment:.leading,spacing:5) {
                                    HStack {
                                        Text(message.status == "completed" && message.preview == nil && message.dot != "local" ? L10n.string("settings.dot_watch_app.task", table: .settings) : status(message.status))
                                            .foregroundStyle(Pulse.tint(message.status))
                                        Spacer(minLength:2)
                                        if let date = message.date {
                                            Text(date,style:.time).lineLimit(1).foregroundStyle(.secondary)
                                        }
                                    }.font(.caption2.weight(.medium))
                                    Text(MessageMarkdown.render(message.preview ?? message.text))
                                        .font(.body).lineLimit(4).multilineTextAlignment(.leading)
                                        .allowsHitTesting(false)
                                }
                            }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("dot.message")
                    }
                } else if let error = phone.error { Text(reason(error)).font(.caption) }
                else { Text(L10n.string("settings.dot_watch_app.no_messages", table: .settings)).font(.footnote).foregroundStyle(.secondary) }
                Button { phone.refresh() } label:{
                    Label(L10n.string("settings.dot_watch_app.refresh", table: .settings),icon:"arrow.clockwise").font(.footnote)
                }.disabled(phone.busy)
            }
            .frame(maxWidth:.infinity,alignment:.leading)
        }
        .contentMargins(.horizontal,13,for:.scrollContent)
        .navigationTitle(id == "local" ? "Dot" : "")
        .sheet(isPresented:$dictating) { if let dot { Dictate(dot:dot) } }
        .navigationDestination(isPresented: Binding(get:{ selected != nil }, set:{ if !$0 { selected = nil } })) {
            if let selected { Reply(message:selected) }
        }
        .onAppear { active = true }
        .onDisappear { active = false }
        .onChange(of:latest?.status) { old,new in if live { Pulse.changed(old,new) } }
        .task(id:traceKey) {
            guard let key = traceKey else { return }
            for _ in 0..<60 {
                let page = await phone.request(.activity(id,key))
                guard !Task.isCancelled, key == traceKey else { return }
                trace = page.events ?? []
                traceID = key
                if let run = page.messages.first,
                   run.status != latest?.status || run.steps != latest?.steps { phone.refresh() }
                guard let run = page.messages.first, ["running","queued"].contains(run.status) else { return }
                do { try await Task.sleep(for:.seconds(6)) } catch { return }
            }
        }
    }
}

struct WristAction: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduced
    func makeBody(configuration: Configuration) -> some View {
        Group {
            if #available(watchOS 26, *) {
                configuration.label.glassEffect(.regular.tint(.cyan.opacity(0.24)).interactive(),in:.capsule)
            } else {
                configuration.label.background(.cyan.opacity(0.2),in:Capsule())
            }
        }
        .scaleEffect(configuration.isPressed && !reduced ? 0.96 : 1)
        .animation(reduced ? nil : .spring(duration:0.2,bounce:0.08), value:configuration.isPressed)
    }
}

private struct Reply:View {
    let message:WristMessage
    @EnvironmentObject var phone:PairedPhone
    @Environment(\.isLuminanceReduced) private var dim
    @Environment(\.scenePhase) private var phase
    @State private var full = ""
    @State private var bodyText = AttributedString()
    @State private var next:Int? = 0
    @State private var busy = false
    @State private var problem:String?
    @State private var events:[WristEvent] = []
    @State private var current:WristMessage?
    @State private var controlPending = false
    @State private var traceError:String?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var expanded = false
    @State private var restart = UUID()
    private var run:WristMessage { current ?? message }
    private var canRead:Bool { message.dot == "local" || run.status == "completed" }

    private func more() async {
        guard let offset = next, !busy, canRead else { return }
        busy = true
        defer { busy = false }
        let page = await phone.request(.read(message.dot,message.id,offset))
        guard !Task.isCancelled else { return }
        problem = page.error.map(reason)
        if let content = page.text {
            let source = full + content
            let parsed = await MessageMarkdown.background(source,cacheable:true)
            guard !Task.isCancelled else { return }
            full = source; next = page.next
            bodyText = parsed
        }
    }

    private func refresh() async {
        guard message.dot != "local" else { return }
        let page = await phone.request(.activity(message.dot,message.id))
        guard !Task.isCancelled else { return }
        traceError = page.error.map(reason)
        if let latest = page.messages.first {
            if latest.status != run.status { phone.refresh() }
            current = latest
            events = page.events ?? []
        }
    }

    private func control(_ action:String) async {
        guard action == run.control, !controlPending else { return }
        controlPending = true
        defer { controlPending = false }
        let result = await phone.request(.control(message.dot,message.id,action))
        if result.receipt == message.id {
            phone.refresh()
            restart = UUID()
        } else { traceError = reason(result.error ?? "link") }
    }

    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                if message.dot != "local" {
                    Text(MessageMarkdown.render(message.text)).font(.footnote).foregroundStyle(.secondary)
                        .lineLimit(2)
                    if events.isEmpty, let steps = run.steps, steps > 0 {
                        Text(stepLabel(steps)).font(.caption2).foregroundStyle(Pulse.tint(run.status))
                    }
                }
                if let action = current?.control {
                    Button { Task { await control(action) } } label: {
                        Label(action == "pause" ? L10n.string("settings.dot_watch_app.pause", table: .settings) : L10n.string("settings.dot_watch_app.resume", table: .settings),
                              icon:action == "pause" ? "pause.fill":"play.fill")
                            .frame(maxWidth:.infinity,minHeight:40)
                    }.buttonStyle(WristAction()).disabled(controlPending || traceError != nil)
                }
                if !events.isEmpty {
                    Button { withAnimation(reduced ? nil : .smooth(duration:0.23)) { expanded.toggle() } } label:{
                        HStack(spacing:6) {
                            Image(icon:"point.3.connected.trianglepath.dotted")
                            Text(L10n.string("settings.dot_watch_app.timeline", table: .settings))
                            Spacer(minLength:0)
                            if let count = run.steps, count > 0 { Text(stepLabel(count)).font(.caption2).foregroundStyle(.secondary) }
                            Image(icon:"chevron.down").imageScale(.small).rotationEffect(.degrees(expanded ? 180 : 0))
                        }.font(.footnote.weight(.medium)).frame(minHeight:36)
                         .foregroundStyle(Pulse.tint(run.status)).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("dot.timeline")
                     .accessibilityValue(expanded ? L10n.string("accessibility.dot_watch_app.expanded", table: .accessibility) : L10n.string("accessibility.dot_watch_app.collapsed", table: .accessibility))
                    if expanded {
                        ForEach(Array(events.enumerated()),id:\.offset) { _,event in
                            VStack(alignment:.leading,spacing:5) {
                                HStack {
                                    Text(event.type.capitalized).font(.footnote.weight(.medium))
                                    Spacer()
                                    if let time = event.date { Text(time,style:.time).font(.caption2).foregroundStyle(.secondary) }
                                }
                                if let text = event.text { Text(MessageMarkdown.render(text)).font(.footnote) }
                            }
                        }
                    }
                }
                if !bodyText.characters.isEmpty {
                    Text(bodyText).font(.body).fixedSize(horizontal:false,vertical:true)
                }
                if let problem { Text(problem).font(.footnote).foregroundStyle(.secondary) }
                if busy || (full.isEmpty && next != nil && problem == nil && traceError == nil && canRead) { ProgressView() }
                else if next != nil && canRead {
                    Button { Task { await more() } } label: {
                        Label(L10n.string("settings.dot_watch_app.read_more", table: .settings),icon:problem == nil ? "chevron.down":"arrow.clockwise")
                    }
                }
                if let traceError {
                    Button { restart = UUID() } label: {
                        Label(traceError,icon:"arrow.clockwise").font(.caption)
                    }
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
        .contentMargins(.horizontal,13,for:.scrollContent)
        .navigationTitle(status(run.status))
        .onChange(of:run.status) { old,new in if !dim && phase == .active { Pulse.changed(old,new) } }
        .task(id:phase == .active && !dim ? restart : nil) {
            guard phase == .active && !dim else { return }
            for _ in 0..<60 {
                await refresh()
                guard !Task.isCancelled else { return }
                if canRead && full.isEmpty { await more() }
                guard ["queued","running"].contains(run.status), traceError == nil else { return }
                do { try await Task.sleep(for:.seconds(6)) } catch { return }
            }
        }
    }
}

private struct Confirm:View {
    let dot:WristDot
    let input:Spoken
    @EnvironmentObject var phone:PairedPhone
    @Environment(\.dismiss) var dismiss
    @State private var sending = false
    @State private var problem:String?
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:9) {
                Text(dot.name).font(.headline).foregroundStyle(.mint)
                Text(input.text)
                if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
                Button {
                    guard !sending else { return }
                    sending = true
                    Task {
                        let response = await phone.request(.send(dot.id,input.text,input.id))
                        sending = false
                        if response.receipt != nil {
                            WKInterfaceDevice.current().play(.success)
                            phone.refresh()
                            dismiss()
                        } else { problem = reason(response.error ?? "link") }
                    }
                } label:{
                    if sending { ProgressView() }
                    else { Label(L10n.string("settings.dot_watch_app.send", table: .settings),icon:"arrow.up.circle.fill") }
                }.disabled(sending || input.text.utf16.count > 3000)
                if input.text.utf16.count > 3000 { Text(L10n.string("settings.dot_watch_app.limit_3_000_characters", table: .settings)) }
            }
        }.padding(.horizontal,10).interactiveDismissDisabled(sending)
    }
}

@MainActor private final class Microphone:ObservableObject {
    @Published private(set) var meter:CGFloat = 0
    @Published private(set) var seconds = 0
    private var recorder:AVAudioRecorder?
    private var file:URL?
    private var tick:Task<Void,Never>?

    func begin(onLimit:@escaping ()->Void) async throws {
        guard await AVAudioApplication.requestRecordPermission() else { throw CocoaError(.fileWriteNoPermission) }
        try Task.checkCancellation()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record,mode:.default)
        try session.setActive(true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".m4a")
        file = url
        let mic = try AVAudioRecorder(url:url,settings:[
            AVFormatIDKey:kAudioFormatMPEG4AAC, AVNumberOfChannelsKey:1, AVSampleRateKey:16000,
            AVEncoderBitRateKey:16000,AVEncoderBitRateStrategyKey:AVAudioBitRateStrategy_Constant
        ])
        mic.isMeteringEnabled = true
        guard mic.record(forDuration:16) else { throw CocoaError(.fileWriteUnknown) }
        recorder = mic
        seconds = 0
        tick = Task { [weak self,weak mic] in
            while !Task.isCancelled,let mic,let self {
                if !mic.isRecording { onLimit(); return }
                mic.updateMeters()
                self.meter = CGFloat(max(0,min(1,(mic.averagePower(forChannel:0)+50)/50)))
                self.seconds = Int(mic.currentTime)
                try? await Task.sleep(for:.milliseconds(90))
            }
        }
    }

    func stop() {
        tick?.cancel()
        tick = nil
        recorder?.stop()
        recorder = nil
        if let file { try? FileManager.default.removeItem(at:file) }
        file = nil
        try? AVAudioSession.sharedInstance().setActive(false)
    }

    func audio() -> Data? {
        recorder?.stop()
        defer { stop() }
        guard let file,let data = try? Data(contentsOf:file),data.count <= 60_000 else { return nil }
        return data
    }
}

private struct Dictate:View {
    let dot:WristDot
    @StateObject private var mic = Microphone()
    @State private var draft:Spoken?
    @State private var listening = false
    @State private var problem:String?
    @State private var attempt = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var phone:PairedPhone

    var body:some View {
        Group {
            if let draft { Confirm(dot:dot,input:draft) }
            else if let problem {
                ScrollView {
                    Text(problem).font(.footnote)
                    Button { attempt = UUID() } label: { Label(L10n.string("settings.dot_watch_app.retry", table: .settings),icon:"arrow.clockwise") }
                }.contentMargins(.horizontal,12,for:.scrollContent)
            } else if listening {
                VStack(spacing:8) {
                    Text(dot.name).font(.headline).lineLimit(1)
                    HStack(spacing:3) {
                        ForEach(0..<15, id:\.self) { i in
                            let gain = 1 - abs(CGFloat(i - 7)) / 8
                            Capsule().fill(.cyan.gradient)
                                .frame(width:3,height: reduceMotion ? 6 : 3 + gain * 21 * mic.meter)
                        }
                    }
                    .frame(height:24).animation(reduceMotion ? nil : .smooth(duration:0.1),value:mic.meter)
                    .accessibilityHidden(true)
                    Button(action:finish) {
                        ZStack {
                            Circle().fill(.red.opacity(0.22)).scaleEffect(reduceMotion ? 1 : 0.80 + mic.meter*0.2)
                                .animation(reduceMotion ? nil : .smooth(duration:0.12),value:mic.meter)
                            Circle().fill(.red).padding(8)
                            RoundedRectangle(cornerRadius:4).fill(.white).frame(width:20,height:20)
                        }.frame(width:80,height:80)
                    }.buttonStyle(.plain).accessibilityLabel(L10n.string("accessibility.dot_watch_app.stop_recording", table: .accessibility))
                    Text("0:\(String(format:"%02d",mic.seconds)) / 0:16").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            } else { ProgressView(L10n.string("settings.dot_watch_app.voice_command", table: .settings)) }
        }
        .task(id:attempt) {
            problem = nil
            do {
                try await mic.begin { finish() }
                listening = true
            } catch {
                mic.stop()
                problem = L10n.string("settings.dot_watch_app.check_microphone_access_on_apple", table: .settings)
            }
        }
        .onDisappear { mic.stop() }
    }

    private func finish() {
        guard listening else { return }
        listening = false
        guard let data = mic.audio() else { problem = reason("silent"); return }
        Task {
            let response = await phone.request(.transcribe(data,Locale.current.identifier))
            if let text = response.text,!text.isEmpty { draft = Spoken(text:text) }
            else { problem = reason(response.error ?? "silent") }
        }
    }
}

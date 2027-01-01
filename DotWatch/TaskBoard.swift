import SwiftUI
import WatchKit

private func words(_ key:String) -> String { L10n.string(key,table:.common) }

extension Color {
    static let coral = Color(red:0.95,green:0.44,blue:0.29)
    static let jade = Color(red:0.27,green:0.78,blue:0.58)
}

private struct TaskMark:View {
    let state:String
    var body:some View {
        switch state {
        case "running": Image(icon:"circle.lefthalf.filled").foregroundStyle(Color.coral)
        case "done": Image(icon:"checkmark.circle.fill").foregroundStyle(Color.jade)
        case "failed": Image(icon:"exclamationmark.circle.fill").foregroundStyle(.red)
        case "stopped": Image(icon:"stop.circle").foregroundStyle(.secondary)
        default: Image(icon:"circle.dotted").foregroundStyle(.secondary)
        }
    }
}
private func stateName(_ state:String) -> String {
    switch state {
    case "running": words("Working")
    case "done": words("Done")
    case "failed": words("Didn’t finish")
    case "stopped": words("Stopped")
    default: words("Waiting")
    }
}

/// What the wrist is good for: say what should get done, then glance at it.
struct TaskBoard:View {
    @EnvironmentObject private var phone:PairedPhone
    @Environment(\.scenePhase) private var scene
    @Environment(\.isLuminanceReduced) private var dim
    @State private var unsent:(text:String,key:UUID)?
    @State private var sending = false

    private func send(_ text:String,_ key:UUID) {
        guard !sending, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
        sending = true
        unsent = (text,key)
        Task {
            let reply = await phone.request(.hand(text,key))
            sending = false
            if reply.receipt != nil {
                unsent = nil
                WKInterfaceDevice.current().play(.success)
                if reply.tasks != nil { phone.take(reply) } else { await phone.refreshDesk() }
            } else { WKInterfaceDevice.current().play(.failure) }
        }
    }

    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(spacing:6) {
                    TextFieldLink(prompt:Text(words("What should get done?"))) {
                        HStack(spacing:8) {
                            Image(icon:"mic.fill")
                            Text(words("New task")).lineLimit(1).minimumScaleFactor(0.75)
                        }.font(.headline).foregroundStyle(.white).frame(maxWidth:.infinity,minHeight:50)
                    } onSubmit:{ send($0,UUID()) }
                    .buttonStyle(CoralAction())
                    .accessibilityIdentifier("task.new")
                    .disabled(sending)

                    if let unsent {
                        Button { send(unsent.text,unsent.key) } label:{
                            HStack(spacing:8) {
                                if sending { ProgressView().frame(width:20) }
                                else { Image(icon:"arrow.clockwise").foregroundStyle(.orange) }
                                VStack(alignment:.leading,spacing:1) {
                                    Text(unsent.text).lineLimit(1)
                                    if !sending { Text(words("Not sent. Tap to try again.")).font(.caption2).foregroundStyle(.secondary) }
                                }
                                Spacer(minLength:0)
                            }
                        }.buttonStyle(Tile()).disabled(sending)
                    }
                    board
                    HStack(spacing:6) {
                        NavigationLink { Inbox() } label:{ place("person.2.fill","Dots") }
                            .accessibilityIdentifier("open.dots")
                        NavigationLink { WatchHealthToday() } label:{
                            place("drop.fill",L10n.string("settings.dot_watch_app.health",table:.settings))
                        }.accessibilityIdentifier("open.health")
                    }.buttonStyle(Tile()).padding(.top,4)
                }
            }
            .contentMargins(.horizontal,8,for:.scrollContent)
            .navigationTitle(words("Tasks"))
            .navigationDestination(for:String.self) { TaskPage(id:$0) }
        }
        .task(id:scene == .active && !dim) {
            guard scene == .active, !dim else { return }
            while !Task.isCancelled {
                await phone.refreshDesk()
                let open = phone.tasks?.contains(where:\.isOpen) == true
                do { try await Task.sleep(for:.seconds(open && !phone.held ? 4 : 30)) } catch { return }
            }
        }
    }
    private func place(_ symbol:String,_ name:String) -> some View {
        VStack(spacing:4) {
            Image(icon:symbol).font(.body)
            Text(name).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth:.infinity)
    }
    @ViewBuilder private var board:some View {
        if let tasks = phone.tasks {
            if phone.held {
                Text(words("Open Veloxity on iPhone to run these.")).font(.caption2).foregroundStyle(.orange).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,6)
            }
            if tasks.isEmpty {
                Text(words("Say what you need. Your iPhone works on it.")).font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,6).padding(.vertical,8)
            }
            ForEach(tasks) { task in
                NavigationLink(value:task.id) {
                    HStack(alignment:.firstTextBaseline,spacing:8) {
                        TaskMark(state:task.state).font(.footnote)
                        VStack(alignment:.leading,spacing:2) {
                            Text(task.title).font(.body).lineLimit(2).multilineTextAlignment(.leading)
                            Text(task.state == "done" ? task.who : stateName(task.state)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength:0)
                    }
                }
                .buttonStyle(Tile())
                .accessibilityIdentifier("task.row")
                .accessibilityElement(children:.ignore)
                .accessibilityLabel(task.title).accessibilityValue(stateName(task.state)).accessibilityAddTraits(.isButton)
            }
        } else if let error = phone.deskError {
            VStack(spacing:6) {
                Text(reason(error)).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button { phone.activate() } label:{ Label(L10n.string("settings.dot_watch_app.retry",table:.settings),icon:"arrow.clockwise") }
            }.padding(.vertical,8)
        } else { ProgressView().padding(.vertical,12) }
    }
}

private struct TaskPage:View {
    let id:String
    @EnvironmentObject private var phone:PairedPhone
    @Environment(\.scenePhase) private var scene
    @Environment(\.isLuminanceReduced) private var dim
    @State private var task:WristTask?
    @State private var source = ""
    @State private var text = AttributedString()
    @State private var next:Int?
    @State private var problem:String?
    @State private var busy = false
    @State private var round = 0

    private var shown:WristTask? { task ?? phone.tasks?.first { $0.id == id } }

    private func read(from offset:Int) async {
        let page = await phone.request(.answer(id,offset))
        guard !Task.isCancelled else { return }
        if let value = page.tasks?.first { task = value }
        guard page.error == nil else { problem = reason(page.error ?? "link"); return }
        guard task?.state == "done" else { problem = page.text; source = ""; text = AttributedString(); next = nil; return }
        problem = nil
        source = (offset == 0 ? "" : source) + (page.text ?? "")
        next = page.next
        text = await MessageMarkdown.background(source,cacheable:true)
    }
    private func ask(_ request:WristRequest) {
        guard !busy else { return }
        busy = true
        Task {
            let reply = await phone.request(request)
            busy = false
            if reply.receipt != nil {
                WKInterfaceDevice.current().play(.click)
                if reply.tasks != nil { phone.take(reply) }
                task = reply.tasks?.first { $0.id == id } ?? task
                round += 1
            } else { problem = reason(reply.error ?? "link") }
        }
    }

    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                if let shown {
                    Text(shown.title).font(.headline).lineLimit(3)
                    HStack(spacing:6) {
                        TaskMark(state:shown.state)
                        Text(shown.isOpen ? stateName(shown.state) : shown.who).foregroundStyle(.secondary)
                    }.font(.footnote)
                }
                if shown?.isOpen == true, phone.held {
                    Text(words("Open Veloxity on iPhone to run these.")).font(.footnote).foregroundStyle(.orange)
                }
                if !text.characters.isEmpty { Text(text).font(.body).fixedSize(horizontal:false,vertical:true) }
                if let problem { Text(problem).font(.footnote).foregroundStyle(.secondary) }
                if next != nil {
                    Button { if let next { Task { await read(from:next) } } } label:{
                        Text(L10n.string("settings.dot_watch_app.read_more",table:.settings)).frame(maxWidth:.infinity)
                    }.buttonStyle(Tile())
                }
                controls
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
        .contentMargins(.horizontal,10,for:.scrollContent)
        .task(id:"\(round) \(scene == .active && !dim)") {
            guard scene == .active, !dim else { return }
            while !Task.isCancelled {
                await read(from:0)
                guard task?.isOpen == true else { return }
                do { try await Task.sleep(for:.seconds(phone.held ? 15 : 3)) } catch { return }
            }
        }
    }
    @ViewBuilder private var controls:some View {
        if let shown {
            if shown.isOpen {
                Button { ask(.act(id,"stop")) } label:{ Label(words("Stop"),icon:"stop.fill").frame(maxWidth:.infinity) }.buttonStyle(Tile()).disabled(busy)
            } else {
                if shown.state != "done" {
                    Button { ask(.act(id,"retry")) } label:{
                        Label(L10n.string("settings.dot_watch_app.retry",table:.settings),icon:"arrow.clockwise").frame(maxWidth:.infinity)
                    }.buttonStyle(Tile()).disabled(busy)
                }
                TextFieldLink(prompt:Text(words("What should change?"))) {
                    Label(words("Reply"),icon:"mic.fill").frame(maxWidth:.infinity)
                } onSubmit:{ if !$0.isEmpty { ask(.follow(id,$0,UUID())) } }
                .buttonStyle(CoralAction()).disabled(busy)
                if shown.state == "done" {
                    HStack(spacing:6) {
                        Button(words("Shorter")) { ask(.follow(id,words("Make it shorter."),UUID())) }
                        Button(words("Next steps")) { ask(.follow(id,words("Turn it into next steps."),UUID())) }
                    }.font(.footnote).lineLimit(1).minimumScaleFactor(0.7).buttonStyle(Tile()).disabled(busy)
                }
            }
        }
    }
}

struct CoralAction:ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.foregroundStyle(.white).padding(.horizontal,12).frame(minHeight:44)
            .background(Color(red:0.84,green:0.31,blue:0.17),in:Capsule())
            .opacity(enabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed && !reduced ? 0.97 : 1)
            .animation(reduced ? nil : .spring(duration:0.2,bounce:0.08),value:configuration.isPressed)
    }
}
struct Tile:ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.padding(.horizontal,12).padding(.vertical,10).frame(maxWidth:.infinity,minHeight:44)
            .background(.white.opacity(configuration.isPressed ? 0.22 : 0.12),in:RoundedRectangle(cornerRadius:18,style:.continuous))
            .opacity(enabled ? 1 : 0.5)
    }
}

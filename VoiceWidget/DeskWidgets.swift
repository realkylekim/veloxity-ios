import AppIntents
import SwiftUI
import WidgetKit

private func words(_ key: String) -> String { L10n.string(key, table: .common) }

private enum Ink {
    static let coral = Color(red: 0.92, green: 0.37, blue: 0.21)
    static let jade = Color(red: 0.16, green: 0.71, blue: 0.51)
}

nonisolated struct DeskEntry: TimelineEntry {
    var date: Date
    var desk: DeskSnapshot
}

nonisolated struct DeskProvider: TimelineProvider {
    private var example: DeskSnapshot {
        DeskSnapshot(work: [.init(id: "1", title: "Compare three venues", who: "Analyst", state: .running, date: .now, thread: ""),
                            .init(id: "2", title: "Draft the invitation", who: "Writer", state: .done, date: .now, thread: "")],
                     chats: [.init(id: "1", title: "Garden party", pinned: true), .init(id: "2", title: "Sourdough starter", pinned: false),
                             .init(id: "3", title: "Physics revision", pinned: false)])
    }
    func placeholder(in context: Context) -> DeskEntry { DeskEntry(date: .now, desk: example) }
    func getSnapshot(in context: Context, completion: @escaping (DeskEntry) -> Void) {
        completion(DeskEntry(date: .now, desk: context.isPreview ? example : .load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<DeskEntry>) -> Void) {
        // The app asks for a new timeline whenever something changes.
        completion(Timeline(entries: [DeskEntry(date: .now, desk: .load())], policy: .never))
    }
}

// MARK: Ask

struct AskWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "si.veloxity.chat.ask", provider: DeskProvider()) { _ in AskView() }
            .configurationDisplayName(words("Ask"))
            .description(words("Start a chat, talk, or hand over a task."))
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

private struct AskView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack { AccessoryWidgetBackground(); Image(icon: "square.and.pencil").font(.title2.weight(.medium)) }
                    .accessibilityLabel(words("Ask"))
                    .widgetURL(DeskLink.chat.url)
            case .accessoryRectangular:
                Label(words("Ask anything"), icon: "square.and.pencil").font(.headline)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .widgetURL(DeskLink.chat.url)
            default: home
            }
        }
        .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
    }
    private var home: some View {
        VStack(spacing: 10) {
            Link(destination: DeskLink.chat.url) {
                HStack {
                    Text(words("Ask anything")).lineLimit(2).minimumScaleFactor(0.8).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if family == .systemMedium {
                        Image(icon: "arrow.up").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .frame(width: 34, height: 34).background(Ink.coral, in: Circle())
                    }
                }
                .padding(.leading, 18).padding(.trailing, 9)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary.opacity(0.7), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            }
            HStack(spacing: 10) {
                spot(.voice, "waveform", "Talk")
                spot(.crew, "person.2", "Hand over")
                if family == .systemMedium { spot(.projects, "folder", "Projects") }
            }
        }
    }
    private func spot(_ link: DeskLink, _ symbol: String, _ name: String) -> some View {
        Link(destination: link.url) {
            HStack(spacing: 7) {
                Image(icon: symbol).font(.body.weight(.medium))
                if family == .systemMedium { Text(words(name)).font(.subheadline).lineLimit(1).minimumScaleFactor(0.7) }
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(.quaternary.opacity(0.7), in: Capsule())
        }
        .accessibilityLabel(words(name))
    }
}

// MARK: Tasks

struct TasksWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "si.veloxity.chat.tasks", provider: DeskProvider()) { TasksView(desk: $0.desk) }
            .configurationDisplayName(words("Tasks"))
            .description(words("What your crew and projects are working on."))
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct TaskMark: View {
    var state: DeskSnapshot.Work.State
    var body: some View {
        switch state {
        case .waiting: Image(icon: "circle.dotted").foregroundStyle(.secondary)
        case .running: Image(icon: "circle.lefthalf.filled").foregroundStyle(Ink.coral)
        case .done: Image(icon: "checkmark.circle.fill").foregroundStyle(Ink.jade)
        case .failed: Image(icon: "exclamationmark.circle.fill").foregroundStyle(.red)
        case .stopped: Image(icon: "stop.circle").foregroundStyle(.secondary)
        }
    }
}

private extension DeskSnapshot.Work.State {
    var name: String {
        switch self {
        case .waiting: words("Waiting")
        case .running: words("Working")
        case .done: words("Done")
        case .failed: words("Didn’t finish")
        case .stopped: words("Stopped")
        }
    }
}

private struct TasksView: View {
    @Environment(\.widgetFamily) private var family
    var desk: DeskSnapshot
    private var count: String { desk.open == 0 ? words("Nothing in progress") : L10n.format("%@ in progress", table: .common, desk.open.formatted()) }
    private var room: Int { family == .systemLarge ? 7 : family == .systemMedium ? 3 : 2 }

    var body: some View {
        Group {
            switch family {
            case .accessoryInline: Label(count, icon: "circle.lefthalf.filled")
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    if desk.open > 0 { Text(desk.open.formatted()).font(.title.weight(.semibold)) }
                    else { Image(icon: "checkmark").font(.title2.weight(.semibold)) }
                }.accessibilityElement().accessibilityLabel(count)
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 2) {
                    Text(count).font(.headline)
                    ForEach(desk.work.prefix(2)) { Text($0.title).font(.caption).lineLimit(1).privacySensitive() }
                }.frame(maxWidth: .infinity, alignment: .leading)
            default: home
            }
        }
        .widgetURL(DeskLink.crew.url)
        .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
    }
    @ViewBuilder private var home: some View {
        if desk.work.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Image(icon: "person.2").font(.title2).foregroundStyle(Ink.coral)
                Spacer(minLength: 0)
                Text(words("Hand over a task")).font(.headline)
                Text(words("It works while you do something else.")).font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: family == .systemSmall ? 8 : 10) {
                Text(count).font(.caption.weight(.medium)).foregroundStyle(desk.open > 0 ? AnyShapeStyle(Ink.coral) : AnyShapeStyle(.secondary))
                ForEach(desk.work.prefix(room)) { work in
                    Link(destination: UUID(uuidString: work.thread).map { DeskLink.thread($0).url } ?? DeskLink.crew.url) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            TaskMark(state: work.state).font(.footnote)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(work.title).font(.subheadline).lineLimit(family == .systemSmall ? 2 : 1).foregroundStyle(.primary)
                                if family != .systemSmall { Text(work.who).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(work.title).accessibilityValue(work.state.name)
                    .privacySensitive()
                }
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

// MARK: Chats

struct ChatsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "si.veloxity.chat.chats", provider: DeskProvider()) { ChatsView(desk: $0.desk) }
            .configurationDisplayName(words("Chats"))
            .description(words("Go back to a pinned or recent chat."))
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct ChatsView: View {
    @Environment(\.widgetFamily) private var family
    var desk: DeskSnapshot
    private var room: Int { family == .systemLarge ? 8 : 3 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if desk.chats.isEmpty {
                Spacer(minLength: 0)
                Text(words("Your chats will be here.")).font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            ForEach(Array(desk.chats.prefix(room).enumerated()), id: \.element.id) { index, chat in
                if index > 0 { Divider() }
                Link(destination: UUID(uuidString: chat.id).map { DeskLink.thread($0).url } ?? DeskLink.chat.url) {
                    HStack(spacing: 8) {
                        Text(chat.title).font(.subheadline).lineLimit(1).foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        if chat.pinned { Image(icon: "pin.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel(words("Pinned")) }
                    }.frame(maxHeight: .infinity)
                }.privacySensitive()
            }
            if !desk.chats.isEmpty, desk.chats.count < room, family == .systemLarge { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(DeskLink.chat.url)
        .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
    }
}

// MARK: Controls

/// For Control Center, the Lock Screen and the Action button.
struct AskControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "si.veloxity.chat.control.ask") {
            ControlWidgetButton(action: OpenURLIntent(DeskLink.chat.url)) { Label(words("Ask"), icon: "square.and.pencil") }
        }.displayName("Ask Veloxity")
    }
}
struct TalkControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "si.veloxity.chat.control.talk") {
            ControlWidgetButton(action: OpenURLIntent(DeskLink.voice.url)) { Label(words("Talk"), icon: "waveform") }
        }.displayName("Talk to Dot")
    }
}
struct HandOverControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "si.veloxity.chat.control.crew") {
            ControlWidgetButton(action: OpenURLIntent(DeskLink.crew.url)) { Label(words("Hand over"), icon: "person.2") }
        }.displayName("Hand over a task")
    }
}

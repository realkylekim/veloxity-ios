import SwiftUI
import WidgetKit

/// Puts a new task one tap away from the watch face and the Smart Stack.
struct NewTaskEntry: TimelineEntry { var date = Date() }

struct NewTaskProvider: TimelineProvider {
    func placeholder(in context: Context) -> NewTaskEntry { .init() }
    func getSnapshot(in context: Context, completion: @escaping (NewTaskEntry) -> Void) { completion(.init()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<NewTaskEntry>) -> Void) {
        completion(Timeline(entries: [.init()], policy: .never))
    }
}

@main struct NewTaskWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "xythera.chat.watch.task", provider: NewTaskProvider()) { _ in NewTaskView() }
            .configurationDisplayName(L10n.string("New task", table: .common))
            .description(L10n.string("Say what you need. Your iPhone works on it.", table: .common))
            .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

private struct NewTaskView: View {
    @Environment(\.widgetFamily) private var family
    private var name: String { L10n.string("New task", table: .common) }
    var body: some View {
        Group {
            switch family {
            case .accessoryInline: Label(name, icon: "mic.fill")
            case .accessoryRectangular:
                HStack(spacing: 10) {
                    Image(icon: "mic.fill").font(.title2).widgetAccentable()
                    VStack(alignment: .leading) {
                        Text(name).font(.headline)
                        Text(L10n.string("What should get done?", table: .common)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            case .accessoryCorner: Image(icon: "mic.fill").font(.title2).widgetAccentable().widgetLabel(name)
            default: ZStack { AccessoryWidgetBackground(); Image(icon: "mic.fill").font(.title2).widgetAccentable() }
            }
        }
        .accessibilityLabel(name)
        .containerBackground(.clear, for: .widget)
    }
}

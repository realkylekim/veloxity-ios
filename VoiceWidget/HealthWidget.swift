import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private let healthURL = URL(string: "veloxity://health")

nonisolated struct OxygenTodayEntry: TimelineEntry {
    var date: Date
    var snapshot: OxygenDaySnapshot
}

nonisolated struct OxygenTodayProvider: TimelineProvider {
    func placeholder(in context: Context) -> OxygenTodayEntry {
        OxygenTodayEntry(date: .now, snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (OxygenTodayEntry) -> Void) {
        let snapshot = context.isPreview ? OxygenDaySnapshot.placeholder : (OxygenStore.loadSnapshot() ?? .empty)
        completion(OxygenTodayEntry(date: .now, snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<OxygenTodayEntry>) -> Void) {
        let snapshot = OxygenStore.loadSnapshot() ?? .empty
        let entry = OxygenTodayEntry(date: .now, snapshot: snapshot)
        completion(Timeline(entries: [entry], policy: .after(OxygenDay.end())))
    }
}

struct OxygenTodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "si.veloxity.chat.health.today", provider: OxygenTodayProvider()) { entry in
            OxygenTodayView(snapshot: entry.snapshot)
        }
        .configurationDisplayName("Health Today")
        .description("Calories left, water, and the next meal.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

private struct OxygenTodayView: View {
    @Environment(\.widgetFamily) private var family
    var snapshot: OxygenDaySnapshot

    private var onHomeScreen: Bool {
        switch family {
        case .systemSmall, .systemMedium: true
        default: false
        }
    }

    private var primaryCount: Int {
        snapshot.calorieGoal > 0 ? snapshot.caloriesLeft : snapshot.calories
    }

    private var primaryCaption: String {
        snapshot.calorieGoal > 0 ? "kcal left" : "kcal logged"
    }

    var body: some View {
        content
            .widgetURL(healthURL)
            .privacySensitive()
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(onHomeScreen ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .containerBackground(for: .widget) {
                if onHomeScreen {
                    LinearGradient(colors: [OxygenInstrument.night, OxygenInstrument.forest],
                                   startPoint: .top, endPoint: .bottom)
                } else {
                    AccessoryWidgetBackground()
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .systemMedium:
            medium
        case .accessoryCircular:
            circular
        case .accessoryRectangular:
            rectangular
        default:
            small
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(primaryCount.formatted()).font(.system(.title, design: .serif, weight: .semibold)).minimumScaleFactor(0.6)
                    Text(primaryCaption).font(.caption)
                }
                Spacer(minLength: 2)
                calorieDial.frame(width: 42, height: 42)
            }
            Spacer(minLength: 4)
            Label("\(snapshot.waterMilliliters) ml", systemImage: "drop.fill")
                .foregroundStyle(OxygenInstrument.aqua)
                .font(.subheadline.weight(.semibold))
            Text("\(snapshot.nextMealTitle) · \(snapshot.nextMealClock)")
                .font(.caption.weight(.medium))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(primaryCount) \(primaryCaption). \(snapshot.waterMilliliters) ml. Next meal \(snapshot.nextMealTitle) at \(snapshot.nextMealClock).")
    }

    private var calorieDial: some View {
        OxygenDial(progress: snapshot.calorieGoal > 0 ? Double(snapshot.calories) / Double(snapshot.calorieGoal) : 0,
                   tint: OxygenInstrument.mint)
    }

    private var medium: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(primaryCount.formatted())
                    .font(.system(size: 34, weight: .semibold, design: .serif))
                    .minimumScaleFactor(0.6)
                Text(primaryCaption).font(.caption.weight(.semibold))
                Spacer(minLength: 4)
                if snapshot.calorieGoal > 0 {
                    Text("\(snapshot.calories) eaten").font(.caption)
                }
                Text(snapshot.nextMealTitle).font(.subheadline.weight(.semibold))
                Text(snapshot.nextMealClock).font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Label("\(snapshot.waterMilliliters) ml", systemImage: "drop.fill")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(OxygenInstrument.aqua)
                Text("of \(snapshot.waterGoalMilliliters) ml").font(.caption)
                ProgressView(value: min(1, Double(snapshot.waterMilliliters) / Double(max(1, snapshot.waterGoalMilliliters))))
                    .tint(OxygenInstrument.aqua)
                Spacer(minLength: 4)
                Button(intent: LogWaterIntent()) {
                    Label("250 ml", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(OxygenInstrument.aqua, in: RoundedRectangle(cornerRadius: 14))
                        .foregroundStyle(OxygenInstrument.night)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Log 250 milliliters of water")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }

    private var circular: some View {
        VStack(spacing: 0) {
            Text("\(primaryCount)")
                .font(.headline.weight(.bold))
                .minimumScaleFactor(0.5)
            Text(snapshot.nextMealTitle)
                .font(.caption2.weight(.semibold))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
        .accessibilityLabel("\(primaryCount) \(primaryCaption). \(snapshot.nextMealTitle).")
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(primaryCount) \(primaryCaption)")
                .font(.headline.weight(.bold))
                .minimumScaleFactor(0.7)
            Label("\(snapshot.waterMilliliters) of \(snapshot.waterGoalMilliliters) ml", systemImage: "drop")
                .font(.caption.weight(.semibold))
            Text("\(snapshot.nextMealTitle) · \(snapshot.nextMealClock)")
                .font(.caption.weight(.medium))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct OxygenActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: OxygenActivityAttributes.self) { context in
            OxygenActivityLockScreen(state: context.state)
                .privacySensitive()
                .widgetURL(healthURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text("\(context.state.caloriesLeft) kcal left")
                        .privacySensitive()
                        .foregroundStyle(OxygenInstrument.mint)
                        .font(.headline.weight(.bold))
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Label("\(context.state.waterMilliliters) ml", systemImage: "drop.fill")
                        .privacySensitive()
                        .foregroundStyle(OxygenInstrument.aqua)
                        .font(.headline.weight(.semibold))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text("\(context.state.calories) of \(context.state.calorieGoal) kcal · \(context.state.nextMealTitle) \(context.state.nextMealClock)")
                        .font(.caption.weight(.semibold))
                        .lineLimit(2)
                        .privacySensitive()
                }
            } compactLeading: {
                Text("\(context.state.caloriesLeft)")
                    .privacySensitive()
                    .font(.caption.weight(.bold))
            } compactTrailing: {
                Text(context.state.nextMealTitle)
                    .privacySensitive()
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
            } minimal: {
                Text("\(context.state.caloriesLeft)")
                    .privacySensitive()
                    .font(.caption2.weight(.bold))
            }
            .widgetURL(healthURL)
        }
    }
}

private struct OxygenActivityLockScreen: View {
    var state: OxygenActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 14) {
            OxygenDial(progress: state.calorieGoal > 0 ? Double(state.calories) / Double(state.calorieGoal) : 0,
                       tint: OxygenInstrument.mint)
                .frame(width: 50)
                .overlay { Image(systemName: "flame").accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 3) {
                Text("\(state.caloriesLeft) kcal left").font(.headline.monospacedDigit())
                Text("\(state.calories) of \(state.calorieGoal) kcal").font(.caption)
                Label("\(state.waterMilliliters) of \(state.waterGoalMilliliters) ml", systemImage: "drop")
                    .font(.caption)
                Text("\(state.nextMealTitle) · \(state.nextMealClock)\(state.nextMealLogged ? " · logged" : "")")
                    .font(.caption.weight(.medium))
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .monospacedDigit()
        .activityBackgroundTint(OxygenInstrument.night)
        .activitySystemActionForegroundColor(.white)
    }
}

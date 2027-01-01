import ActivityKit
import SwiftUI
import WidgetKit

private typealias Phase = VoiceActivityAttributes.ContentState

private extension Phase {
    var symbol: String {
        switch self {
        case .ready: "waveform"
        case .listening: "mic.fill"
        case .reviewing: "text.bubble"
        case .replying: "ellipsis.bubble.fill"
        case .paused: "mic.slash.fill"
        case .ended: "phone.down.fill"
        }
    }

    var accent: Color {
        switch self {
        case .listening: .mint
        case .paused, .ended: .secondary
        default: .cyan
        }
    }

    var description: String {
        switch self {
        case .ready: return L10n.string("voice.widget.phase.ready", table: .voice, defaultValue: "Voice conversation")
        case .listening: return L10n.string("voice.widget.phase.listening", table: .voice, defaultValue: "Listening")
        case .reviewing: return L10n.string("voice.widget.phase.reviewing", table: .voice, defaultValue: "Review voice draft")
        case .replying: return L10n.string("voice.widget.phase.replying", table: .voice, defaultValue: "Replying")
        case .paused: return L10n.string("voice.widget.phase.paused", table: .voice, defaultValue: "Voice paused")
        case .ended: return L10n.string("voice.widget.phase.ended", table: .voice, defaultValue: "Voice ended")
        }
    }
}

private struct VoiceClock: View {
    let start: Date
    let phase: Phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if phase == .paused || phase == .ended {
                Image(icon:phase == .paused ? "pause.fill" : "checkmark")
                    .accessibilityLabel(phase.description)
            } else {
                Text(start,style:.timer)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
                    .multilineTextAlignment(.trailing)
            }
        }
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
    }
}

@main struct VeloxityWidgets: WidgetBundle {
    var body: some Widget {
        VoiceWidget()
        AskWidget()
        TasksWidget()
        ChatsWidget()
        AskControl()
        TalkControl()
        HandOverControl()
        OxygenTodayWidget()
        OxygenActivityWidget()
        MeshWidget()
    }
}

struct VoiceWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for:VoiceActivityAttributes.self) { context in
            let phase:Phase = context.isStale ? .paused : context.state
            HStack(spacing:14) {
                Image(icon:phase.symbol)
                    .font(.title2.weight(.medium))
                    .foregroundStyle(phase.accent)
                    .frame(width:44,height:44)
                    .background(phase.accent.opacity(0.15),in:Circle())
                    .accessibilityHidden(true)
                VStack(alignment:.leading,spacing:3) {
                    Text("Veloxity").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Text(phase.description).font(.headline).lineLimit(2)
                }
                Spacer(minLength:0)
                VoiceClock(start:context.attributes.startedAt,phase:phase)
                    .font(.title3.weight(.medium)).frame(width:88,alignment:.trailing)
            }
            .padding(.horizontal,18).padding(.vertical,14)
            .activityBackgroundTint(Color(red:0.04,green:0.13,blue:0.24))
            .activitySystemActionForegroundColor(.white)
            .environment(\.colorScheme,.dark)
        } dynamicIsland: { context in
            let phase:Phase = context.isStale ? .paused : context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(icon:phase.symbol).font(.title2).foregroundStyle(phase.accent)
                        .padding(.leading,8).accessibilityLabel(phase.description)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VoiceClock(start:context.attributes.startedAt,phase:phase)
                        .font(.headline).frame(width:80,alignment:.trailing).padding(.trailing,8)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(phase.description).font(.headline)
                        Spacer()
                        Text("Veloxity").font(.caption).foregroundStyle(.secondary)
                    }.padding(.horizontal,8).padding(.vertical,4)
                }
            } compactLeading: {
                Image(icon:phase.symbol).foregroundStyle(phase.accent).accessibilityLabel(phase.description)
            } compactTrailing: {
                VoiceClock(start:context.attributes.startedAt,phase:phase)
                    .font(.caption.weight(.medium)).frame(width:46,alignment:.trailing)
            } minimal: {
                Image(icon:phase.symbol).foregroundStyle(phase.accent).accessibilityLabel(phase.description)
            }
            .keylineTint(phase.accent)
        }
    }
}

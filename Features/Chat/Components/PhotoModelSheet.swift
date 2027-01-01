import SwiftUI

struct PhotoModelSheet: View {
    @ObservedObject var options: PhotoOptions
    let preview: Data
    let accept: (PhotoModel) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var type
    @State private var thumbnail: CGImage?
    @State private var reload = 0

    private var animation: Animation? { reduceMotion ? nil : .smooth(duration: 0.28) }
    private let ink = Color(uiColor: .label)
    private var secondaryInk: Color { ink.opacity(0.82) }
    private var explanation: String {
        if options.tooMany { return L10n.string("api.error.attachment.too_many", table: .errors) }
        if options.count > 3 && options.scope == .device { return L10n.string("photo.limit", table: .chat) }
        if options.hasTool { return L10n.string("photo.tool", table: .chat) }
        if options.offline && options.scope != .device { return L10n.string("photo.reconnect", table: .chat) }
        if case .provider = options.scope { return L10n.string("photo.provider", table: .chat) }
        return L10n.string("photo.reason", table: .chat)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Group {
                    if let thumbnail { Image(decorative: thumbnail, scale: 1).resizable().scaledToFill() }
                    else { Image(icon: "photo").foregroundStyle(secondaryInk) }
                }
                .frame(width: 50, height: 50)
                .clipShape(.rect(cornerRadius: 13))
                .accessibilityHidden(true)
                Text(L10n.string("photo.title", table: .chat))
                    .font(.face(.title2,.semibold)).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                Button { dismiss() } label: {
                    Image(icon: "xmark").font(.face(.body,.medium)).frame(width: 30, height: 30)
                }
                .buttonStyle(.glass).buttonBorderShape(.circle).frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel(L10n.string("Close")).accessibilityIdentifier("photo.close")
            }
            .padding(.horizontal, 22).padding(.top, 26).padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(explanation).font(.callout).foregroundStyle(secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                    if let active = options.working {
                        installation(active)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    } else {
                        choices
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .animation(animation, value: options.working?.id)
        .animation(animation, value: options.items.map(\.id))
        .animation(animation, value: options.message)
        .task { thumbnail = await DraftImageDecoder.shared.decode(preview, pixels: 160) }
        .task(id: reload) {
            await options.load()
            guard !Task.isCancelled, options.working == nil, let model = options.detected else { return }
            accept(model)
            dismiss()
        }
        .onDisappear { options.stop() }
    }

    @ViewBuilder private var choices: some View {
        if let message = options.message {
            Label(message, icon: "exclamationmark.circle")
                .font(.subheadline).accessibilityIdentifier("photo.failure")
        }
        if !options.tooMany {
            let first = options.items.first { $0.available && (!options.offline || $0.fit?.download == 0 || $0.model == .apple) }
            ForEach(options.items) { item in
                if item.id != options.items.first?.id { Divider() }
                row(item, primary: item.id == first?.id)
            }
            if options.loading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 44)
            } else if options.offline || first == nil {
                if options.offline && options.scope == .device {
                    Text(L10n.string("photo.reconnect", table: .chat)).font(.subheadline).foregroundStyle(secondaryInk)
                } else if !options.offline && options.items.isEmpty && options.unknown == nil && options.count <= 3 {
                    Text(L10n.string("photo.unavailable", table: .chat)).font(.subheadline).foregroundStyle(secondaryInk)
                }
                if let model = options.unknown {
                    Button(L10n.format("photo.try", table: .chat, model.title)) {
                        use(.init(model: model, fit: nil))
                    }.buttonStyle(.glass).controlSize(.large)
                }
                Button { reload += 1 } label: {
                    Label(L10n.string("Try again"), icon: "arrow.clockwise")
                }.buttonStyle(.glass).controlSize(.large).accessibilityIdentifier("photo.retry")
            }
        }
        if options.tooMany || (options.items.isEmpty && options.count > 3) {
            Button(L10n.string("photo.review", table: .chat)) { dismiss() }
                .buttonStyle(.glassProminent).controlSize(.large).tint(ink).foregroundStyle(Color(uiColor: .systemBackground))
        }
    }

    private func row(_ item: PhotoOptions.Option, primary: Bool) -> some View {
        let size = item.fit?.download ?? 0
        let enabled = item.available && (!options.offline || size == 0)
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                              : AnyLayout(HStackLayout(spacing: 10))
        return VStack(alignment: .leading, spacing: 9) {
            if !item.model.onDevice && options.scope == .device {
                Text(L10n.string("companion.remoteNotice", table: .voice))
                    .foregroundStyle(secondaryInk).font(.subheadline)
            }
            layout {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.model.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    if let fit = item.fit {
                        Text(L10n.format("photo.memory", table: .chat, DeviceProfile.size(fit.memory)))
                            .font(.subheadline).foregroundStyle(secondaryInk)
                        HStack(spacing: 6) {
                            if size > 0 {
                                Image(icon: "arrow.down.circle").accessibilityHidden(true)
                                Text(DeviceProfile.size(size)).monospacedDigit()
                                if item.available { Text(verbatim: "·").accessibilityHidden(true) }
                            }
                            if item.available {
                                Image(icon: "checkmark.circle").accessibilityHidden(true)
                                Text(L10n.string("Compatible"))
                            }
                        }
                        .font(.face(.footnote,.medium)).foregroundStyle(secondaryInk)
                    } else {
                        Label(item.model.onDevice ? L10n.string("On this device") : L10n.string("companion.online", table: .voice),
                              icon: item.model.onDevice ? "iphone" : "cloud")
                            .font(.subheadline).foregroundStyle(secondaryInk)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                let title = size > 0 ? L10n.string("Download") : L10n.string("hub.action.use", table: .settings)
                let button = Button(title) { use(item) }
                    .controlSize(.large).disabled(!enabled)
                    .accessibilityLabel(title + " " + item.model.title)
                    .accessibilityIdentifier("photo.choose." + item.id)
                if primary { button.buttonStyle(.glassProminent).tint(ink).foregroundStyle(Color(uiColor: .systemBackground)) }
                else { button.buttonStyle(.glass) }
            }
            if let fit = item.fit, !item.available {
                Label(!fit.fits ? L10n.string("photo.limited", table: .chat)
                      : L10n.string("common.local.not_enough_storage"), icon: "exclamationmark.circle")
                    .font(.face(.footnote,.medium)).foregroundStyle(secondaryInk)
            }
        }
    }

    private func use(_ option: PhotoOptions.Option) {
        options.choose(option) { model in
            accept(model)
            dismiss()
        }
    }

    private func installation(_ option: PhotoOptions.Option) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(option.model.title).font(.headline)
            if let progress = options.progress {
                ProgressView(value: progress).tint(ink)
                    .accessibilityLabel(option.model.title)
                HStack {
                    Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    Spacer()
                    Button(options.paused ? L10n.string("Resume") : L10n.string("Pause")) {
                        if options.paused { use(option) } else { options.pause() }
                    }.controlSize(.large).buttonStyle(.glass)
                }
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(L10n.string("settings.custom_provider_settings.checking", table: .settings))
                }
            }
        }
    }
}

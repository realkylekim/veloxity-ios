import UIKit

private extension TactileEvent {
    var title: String {
        switch self {
        case .completion: L10n.string("Inline replies", table: .common)
        case .traitTick: L10n.string("common.haptic_lab.fine_adjustment", table: .common)
        case .traitSnap: L10n.string("common.haptic_lab.magnetic_snap", table: .common)
        case .traitRelease: L10n.string("common.haptic_lab.release", table: .common)
        case .detent: L10n.string("Snap point", table: .common)
        case .tab: L10n.string("Switch tab", table: .common)
        case .drawer: L10n.string("Slide sidebar", table: .common)
        case .expand: L10n.string("Expand", table: .common)
        case .retract: L10n.string("Collapse", table: .common)
        case .confirm: L10n.string("Confirm", table: .common)
        case .settle: L10n.string("Spring settling", table: .common)
        case .effortUp: L10n.string("Increase effort", table: .common)
        case .effortDown: L10n.string("Decrease effort", table: .common)
        case .effortLimit: L10n.string("Effort limit", table: .common)
        case .photoAdd: L10n.string("Select photo", table: .common)
        case .photoRemove: L10n.string("Deselect photo", table: .common)
        case .send: L10n.string("Send", table: .common)
        case .cancel: L10n.string("Stop generating", table: .common)
        case .retry: L10n.string("Regenerate", table: .common)
        case .copy: L10n.string("Copy", table: .common)
        case .bookmark: L10n.string("Bookmark", table: .common)
        case .reaction: L10n.string("Reaction", table: .common)
        case .delete: L10n.string("Delete", table: .common)
        case .success: L10n.string("Success", table: .common)
        case .warning: L10n.string("Warning", table: .common)
        case .thinking: L10n.string("Thinking", table: .common)
        case .ultra: L10n.string("Ultra", table: .common)
        case .pro: L10n.string("Pro", table: .common)
        case .firstToken: L10n.string("Reply begins", table: .common)
        case .temporaryIn: L10n.string("Enter temporary chat", table: .common)
        case .temporaryOut: L10n.string("Leave temporary chat", table: .common)
        case .voiceReady: L10n.string("Voice connected", table: .common)
        case .voiceListen: L10n.string("Start listening", table: .common)
        case .voiceStop: L10n.string("Stop listening", table: .common)
        case .voiceInterrupt: L10n.string("Interruption", table: .common)
        case .mute: L10n.string("Mute", table: .common)
        case .unmute: L10n.string("Unmute", table: .common)
        case .waterTick: L10n.string("Water scale", table: .common)
        case .pour: L10n.string("Log water", table: .common)
        case .waterGoal: L10n.string("Water goal reached", table: .common)
        case .mealSaved: L10n.string("Meal saved", table: .common)
        case .placeSelected: L10n.string("Place selected", table: .common)
        case .voiceExit: L10n.string("End call", table: .common)
        case .journalFilter: L10n.string("common.haptic_lab.journal_filter", table: .common)
        case .journalCompose: L10n.string("common.haptic_lab.journal_compose", table: .common)
        case .journalSync: L10n.string("common.haptic_lab.journal_sync", table: .common)
        case .journalJump: L10n.string("common.haptic_lab.journal_jump", table: .common)
        case .checkpointCapture: L10n.string("common.haptic_lab.checkpoint_capture", table: .common)
        case .checkpointScrub: L10n.string("common.haptic_lab.timeline_scrub", table: .common)
        case .checkpointSnap: L10n.string("common.haptic_lab.timeline_snap", table: .common)
        case .checkpointBoundary: L10n.string("common.haptic_lab.timeline_boundary", table: .common)
        case .checkpointRestore: L10n.string("common.haptic_lab.checkpoint_restore", table: .common)
        case .checkpointFork: L10n.string("common.haptic_lab.checkpoint_fork", table: .common)
        }
    }
}

/// A local editor. The trace and hardware player share the same control points.
final class HapticLab: UIViewController {
    private typealias Adjustment = (name: String, key: WritableKeyPath<HapticTuning, Float>, range: ClosedRange<Float>)
    private let adjustments: [Adjustment] = [
        ("Intensity", \.intensity, 0.25...1.5), ("Sharpness", \.sharpness, -0.5...0.5),
        ("Duration", \.duration, 0.6...1.5), ("Attack", \.attack, 0.5...2),
        ("Decay", \.decay, 0.5...2), ("Curvature", \.curvature, 0.4...2.5)
    ]
    private let engine = TouchFeedback.shared
    private var event = TactileEvent.thinking
    private var tuning = HapticTuning()
    private var sliders = [UISlider]()
    private var values = [UILabel]()
    private weak var editingSlider: UISlider?
    private let trace = EnvelopeView()
    private let picker = UIButton()
    private let play = UIButton()
    private let duration = UILabel()
    private let reset = UIButton()
    private let accent = TideTheme.controlAccent.color

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.string("Haptic Lab", table: .common)
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "lab.close"
        let scroll = UIScrollView()
        view.install(scroll)
        scroll.pinEdges(to: view)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        scroll.install(stack)
        let readable = scroll.frameLayoutGuide
        let width = stack.widthAnchor.constraint(equalTo: readable.widthAnchor, constant: -48)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -28),
            stack.centerXAnchor.constraint(equalTo: readable.centerXAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 540), width,
            scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: readable.widthAnchor)
        ])

        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        config.imagePlacement = .trailing
        config.imagePadding = 8
        config.contentInsets = .zero
        config.baseForegroundColor = .label
        config.titleTextAttributesTransformer = .init { attributes in
            var result = attributes
            result.font = UIFont.preferredFont(forTextStyle: .title2)
            return result
        }
        picker.configuration = config
        picker.contentHorizontalAlignment = .leading
        picker.showsMenuAsPrimaryAction = true
        picker.accessibilityIdentifier = "lab.event"
        picker.titleLabel?.numberOfLines = 0
        duration.font = .preferredFont(forTextStyle: .subheadline)
        duration.adjustsFontForContentSizeCategory = true
        duration.textColor = .secondaryLabel
        duration.setContentCompressionResistancePriority(.required, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [picker, duration])
        header.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        header.spacing = 8
        picker.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        duration.textAlignment = .right
        duration.setContentHuggingPriority(.required, for: .horizontal)
        header.alignment = header.axis == .vertical ? .leading : .center
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { [weak header] (lab: HapticLab, _) in
            let expanded = lab.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            header?.axis = expanded ? .vertical : .horizontal
            header?.alignment = expanded ? .leading : .center
        }
        header.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        stack.addArrangedSubview(header)
        trace.heightAnchor.constraint(equalToConstant: 96).isActive = true
        trace.contentMode = .redraw
        trace.backgroundColor = .clear
        trace.isAccessibilityElement = true
        trace.accessibilityLabel = L10n.string("accessibility.haptic_lab.intensity_and_sharpness_over_time", table: .accessibility)
        let key = UIStackView()
        key.spacing = 16
        key.distribution = .fillEqually
        for (index, name) in ["Intensity","Sharpness"].enumerated() {
            let label = UILabel()
            label.text = (index == 0 ? "━  " : "┄  ") + L10n.string(name, table: .common)
            label.textColor = index == 0 ? accent : .secondaryLabel
            label.font = .preferredFont(forTextStyle: .caption1)
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
            label.isAccessibilityElement = false
            key.addArrangedSubview(label)
        }
        stack.addArrangedSubview(key)
        stack.setCustomSpacing(4, after: key)
        stack.addArrangedSubview(trace)

        let controls = UIStackView(arrangedSubviews: [play, reset])
        controls.spacing = 14
        stack.addArrangedSubview(controls)
        var preview: UIButton.Configuration
        var restore: UIButton.Configuration
        if #available(iOS 26, *) {
            preview = .prominentGlass()
            restore = .glass()
        } else {
            preview = .filled()
            restore = .tinted()
        }
        preview.baseBackgroundColor = accent
        preview.baseForegroundColor = TideTheme.onAccent
        preview.title = L10n.string("Preview", table: .common)
        preview.image = UIImage(systemName: "play.fill")
        preview.imagePadding = 8
        let canPreview = engine.supportsHaptics && DisplayOptions.haptics
        if !canPreview {
            preview.background.backgroundColor = .tertiarySystemFill
            preview.baseBackgroundColor = .clear
            preview.baseForegroundColor = .secondaryLabel
        }
        play.configuration = preview
        play.accessibilityIdentifier = "lab.preview"
        play.addAction(UIAction { [weak self] _ in self?.preview() }, for: .touchUpInside)
        restore.image = UIImage(systemName: "arrow.counterclockwise")
        restore.baseForegroundColor = .label
        reset.configuration = restore
        reset.accessibilityLabel = L10n.string("accessibility.haptic_lab.reset_this_pattern", table: .accessibility)
        reset.accessibilityIdentifier = "lab.reset"
        reset.addAction(UIAction { [weak self] _ in self?.resetPattern() }, for: .touchUpInside)
        controls.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        reset.widthAnchor.constraint(equalTo: reset.heightAnchor).isActive = true
        play.isEnabled = canPreview
        if !play.isEnabled {
            let status = UILabel()
            status.text = L10n.string(!DisplayOptions.haptics ? "Haptics are off. Enable them in Settings to preview." : "This device can edit patterns but can’t play them.", table: .common)
            status.textColor = .secondaryLabel
            status.font = .preferredFont(forTextStyle: .footnote)
            status.adjustsFontForContentSizeCategory = true
            status.numberOfLines = 0
            stack.addArrangedSubview(status)
        }
        for (index, adjustment) in adjustments.enumerated() {
            let label = UILabel(), value = UILabel()
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
            label.text = L10n.string(adjustment.name, table: .common)
            value.textColor = .secondaryLabel
            value.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .monospacedDigitSystemFont(ofSize: 15, weight: .medium))
            value.adjustsFontForContentSizeCategory = true
            value.textAlignment = .right
            value.setContentHuggingPriority(.required, for: .horizontal)
            value.setContentCompressionResistancePriority(.required, for: .horizontal)
            label.isAccessibilityElement = false
            value.isAccessibilityElement = false
            values.append(value)
            let row = UIStackView(arrangedSubviews: [label, value])
            row.spacing = 6
            stack.addArrangedSubview(row)
            stack.setCustomSpacing(0, after: row)
            let slider = UISlider()
            slider.minimumValue = adjustment.range.lowerBound
            slider.maximumValue = adjustment.range.upperBound
            slider.minimumTrackTintColor = accent
            slider.accessibilityIdentifier = "lab." + adjustment.name
            slider.accessibilityLabel = label.text
            slider.tag = index
            slider.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            slider.addAction(UIAction { [weak self, weak slider] _ in
                self?.editingSlider = slider
                self?.engine.prepare()
            }, for: .touchDown)
            slider.addTarget(self, action: #selector(changed), for: .valueChanged)
            slider.addTarget(self, action: #selector(commit), for: [.touchUpInside,.touchUpOutside])
            slider.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                editingSlider = nil
                load(event)
            }, for: .touchCancel)
            sliders.append(slider)
            stack.addArrangedSubview(slider)
        }
        load(event)
    }

    private func load(_ selection: TactileEvent) {
        event = selection
        tuning = engine.tuning(for: event)
        picker.configuration?.title = event.title
        let groups: [(String, String, [TactileEvent])] = [
            ("Navigation", "square.grid.2x2", [.detent,.tab,.drawer,.expand,.retract,.confirm,.settle]),
            (L10n.string("common.haptic_lab.personality_studio", table: .common),"brain",[.traitTick,.traitSnap,.traitRelease]),
            ("Photos", "photo", [.photoAdd,.photoRemove]),
            ("Messages", "bubble.left", [.send,.cancel,.retry,.copy,.bookmark,.reaction,.delete,.success,.warning]),
            ("Modes", "dial.medium", [.effortUp,.effortDown,.effortLimit,.thinking,.ultra,.pro,.firstToken,.temporaryIn,.temporaryOut]),
            ("Health", "heart", [.waterTick,.pour,.waterGoal,.mealSaved,.placeSelected]),
            ("Voice", "waveform", [.voiceReady,.voiceListen,.voiceStop,.voiceInterrupt,.mute,.unmute,.voiceExit])
        ]
        picker.menu = UIMenu(children: groups.map { title, symbol, events in
            UIMenu(title: L10n.string(title, table: .common), image: UIImage(systemName: symbol), children: events.map { choice in
                UIAction(title: choice.title, state: event == choice ? .on : .off) { [weak self] _ in
                    self?.load(choice)
                }
            })
        })
        for (i, item) in adjustments.enumerated() {
            sliders[i].value = tuning[keyPath: item.key]
            updateValue(i)
        }
        redraw()
    }

    private func updateValue(_ index: Int) {
        let value = sliders[index].value
        let text = value.formatted(.number.precision(.fractionLength(2)))
        let display = adjustments[index].key == \.sharpness ? (value > 0 ? "+" : "") + text : text + "×"
        values[index].text = display
        sliders[index].accessibilityValue = display
    }

    private func redraw() {
        let length = TactilePattern.duration(event, tuning: tuning)
        duration.text = Measurement(value: length * 1000, unit: UnitDuration.milliseconds)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
        trace.accessibilityValue = duration.text
        trace.sharpness = TactilePattern.sharpnessSamples(event, tuning: tuning)
        trace.samples = TactilePattern.samples(event, tuning: tuning)
        reset.isEnabled = tuning != HapticTuning()
    }

    @objc private func changed(_ slider: UISlider) {
        tuning[keyPath: adjustments[slider.tag].key] = slider.value
        updateValue(slider.tag)
        redraw()
        if editingSlider !== slider && !slider.isTracking { commit() }
    }
    @objc private func commit() {
        editingSlider = nil
        guard tuning != engine.tuning(for: event) else { return }
        engine.setTuning(tuning, for: event)
        preview()
    }
    private func resetPattern() {
        engine.setTuning(.init(), for: event)
        load(event)
        preview()
    }
    private func preview() {
        engine.preview(event, tuning: tuning)
    }
}

private final class EnvelopeView: UIView {
    var sharpness: [CGPoint] = []
    var samples: [CGPoint] = [] { didSet { setNeedsDisplay() } }
    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), !samples.isEmpty else { return }
        let area = bounds.insetBy(dx: 2, dy: 5)
        ctx.setFillColor(UIColor.tertiaryLabel.cgColor)
        for i in 0...32 {
            let x = area.minX + CGFloat(i) / 32 * area.width
            ctx.fill(CGRect(x: x, y: area.maxY, width: 1, height: i % 8 == 0 ? 5 : 2))
        }
        let accent = TideTheme.controlAccent.color
        let line = UIBezierPath()
        for (i, point) in samples.enumerated() {
            let p = CGPoint(x: area.minX + area.width * point.x, y: area.maxY - area.height * point.y)
            if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
        }
        accent.setStroke()
        line.lineJoinStyle = .round
        line.lineWidth = 2
        line.stroke()
        line.addLine(to: CGPoint(x: area.minX, y: area.maxY))
        line.close()
        ctx.saveGState()
        line.addClip()
        if let gradient = CGGradient(colorsSpace: nil, colors: [accent.withAlphaComponent(0.43).cgColor, accent.withAlphaComponent(0.025).cgColor] as CFArray, locations: [0,1]) {
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: line.bounds.minY), end: CGPoint(x: 0, y: area.maxY), options: [])
        }
        ctx.restoreGState()
        ctx.setStrokeColor(UIColor.secondaryLabel.cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [4,4])
        ctx.addLines(between: sharpness.map {
            CGPoint(x: area.minX + area.width * $0.x, y: area.maxY - area.height * $0.y)
        })
        ctx.strokePath()
    }
}

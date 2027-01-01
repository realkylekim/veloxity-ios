import UIKit
import SwiftUI
import SwiftData

/// The full journal stays in Application Support, outside the widget group.
@MainActor enum OxygenModels {
    static let container:ModelContainer? = {
        let schema = Schema([HealthProfile.self, MealEntry.self])
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-journal-in-memory") {
            let scratch = ModelConfiguration(schema:schema,isStoredInMemoryOnly:true,groupContainer:.none,cloudKitDatabase:.none)
            return try? ModelContainer(for:schema,configurations:[scratch])
        }
        #endif
        let config = ModelConfiguration("Health",schema:schema,groupContainer:.none,cloudKitDatabase:.none)
        return try? ModelContainer(for:schema,configurations:[config])
    }()

    static func observe() {
        OxygenHooks.republish = { OxygenPublisher.publish() }
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),nil,{ _,_,_,_,_ in
            Task { @MainActor in DietLibrary.shared.reloadFromStoreAndPublish() }
        },OxygenStore.darwinName as CFString,nil,.deliverImmediately)
    }

    static func refreshIfEnabled() {
        guard OxygenStore.loadSnapshot() != nil else { return }
        DietLibrary.shared.reloadFromStoreAndPublish()
    }
}

@MainActor final class HealthController:UIViewController {
    private var chrome: DuoHeader!
    private let settings = HealthPresentation()
    private weak var journalHost: UIViewController?
    private let heading = label("Health", .list)
    private var mapVisible = false
    private var tabs: GlassTabs?
    private var tabCenter: NSLayoutConstraint?

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let space = workspaceSpacing
        chrome.top.constant = space.top
        chrome.start.constant = space.controls
        chrome.end.constant = -space.controls
        chrome.update(in: self, actions: 2)
        if settings.gutter != space.controls { settings.gutter = space.controls }
        // Match PadSidebar's compose button. The rail already accounts for the
        // action stack's eight-point bottom margin. iPad keeps that margin.
        let baseline = DuoActionRail.footerOffset(in: self) ?? -(space.bottom + 8)
        tabCenter?.constant = baseline - TideTheme.hit / 2
        // On Duo the page title carries the hierarchy. No empty header above it.
        heading.isHidden = mapVisible || chrome.rail != nil || !settings.available
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let inset = chrome.rail == nil ? max(0, chrome.row.layoutFrame.maxY - view.safeAreaInsets.top) : 0
        let bottom: CGFloat
        if let tabs, !tabs.isHidden, !tabs.frame.isEmpty {
            bottom = max(0, view.safeAreaLayoutGuide.layoutFrame.maxY - tabs.frame.minY + 10)
        } else {
            bottom = 0
        }
        if let host = journalHost {
            let old = host.additionalSafeAreaInsets
            if abs(old.top - inset) > 0.5 || abs(old.bottom - bottom) > 0.5 {
                host.additionalSafeAreaInsets = UIEdgeInsets(top: inset, left: 0, bottom: bottom, right: 0)
            }
        }
        let width = view.safeAreaLayoutGuide.layoutFrame.width
        if width > 0, width != settings.width { settings.width = width }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(OxygenColor.canvas)
        let close = GlyphButton("chevron.backward", "Back") { [weak self] in
            self?.finishDetail()
        }
        close.accessibilityIdentifier = "health.close"
        let preferences = GlyphButton("gearshape", "Health settings") { [weak self] in
            TouchFeedback.shared.play(.expand)
            self?.settings.presented = true
        }
        preferences.accessibilityIdentifier = "health.settings"
        preferences.isHidden = true
        // A SwiftUI control positioned outside the safe host is clipped on Duo.
        // Places borrows Settings' physical slot, leaving Back in the first slot.
        let locate = GlyphButton("location.fill", "Use my location") { [weak self] in
            self?.settings.locateRevision &+= 1
        }
        locate.accessibilityLabel = healthText("locate")
        locate.accessibilityIdentifier = "health.places.locate"
        locate.isHidden = true
        settings.locating = { [weak locate] active in
            locate?.isEnabled = !active
            if #available(iOS 26, *) { locate?.configuration?.showsActivityIndicator = active }
        }
        settings.setAvailable = { [weak self, weak preferences] available in
            guard let self else { return }
            self.settings.available = available
            self.tabs?.isHidden = !available
            preferences?.isHidden = !available || self.mapVisible
            self.view.setNeedsLayout()
        }
        settings.mapVisible = { [weak self, weak preferences, weak locate] shown in
            guard let self else { return }
            self.mapVisible = shown
            preferences?.isHidden = shown || !self.settings.available
            locate?.isHidden = !shown
            self.view.setNeedsLayout()
        }

        heading.textColor = UIColor(OxygenColor.fieldInk)
        heading.accessibilityTraits.insert(.header)
        heading.font = .face(forTextStyle:.headline)
        heading.numberOfLines = 1
        heading.adjustsFontSizeToFitWidth = true
        heading.minimumScaleFactor = 0.65
        heading.isHidden = true
        view.install(close)
        view.install(heading)
        view.install(preferences)
        view.install(locate)
        let safe = view.safeAreaLayoutGuide
        chrome = DuoHeader(in: view, lead: close, trail: preferences, title: heading)
        NSLayoutConstraint.activate([
            heading.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            heading.centerYAnchor.constraint(equalTo: chrome.row.centerYAnchor),
            locate.centerXAnchor.constraint(equalTo: preferences.centerXAnchor),
            locate.centerYAnchor.constraint(equalTo: preferences.centerYAnchor)
        ])
        guard let store = OxygenModels.container else {
            let unavailable = WorkspaceState("externaldrive.badge.exclamationmark","Can’t open Health","Your journal couldn’t be opened. Check available storage and reopen Health.")
            view.install(unavailable)
            unavailable.centerXAnchor.constraint(equalTo:safe.centerXAnchor).isActive = true
            unavailable.centerYAnchor.constraint(equalTo:safe.centerYAnchor).isActive = true
            unavailable.widthAnchor.constraint(equalTo:safe.widthAnchor,multiplier:0.8).isActive = true
            return
        }
        installWorkspaceTabs()
        let host = UIHostingController(rootView:HealthJournal(settings: settings).tint(OxygenColor.accent).modelContainer(store).typed())
        addChild(host)
        view.install(host.view)
        host.view.backgroundColor = UIColor(OxygenColor.canvas)
        host.view.clipsToBounds = true
        journalHost = host
        view.sendSubviewToBack(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo:view.topAnchor),
            host.view.leftAnchor.constraint(equalTo:safe.leftAnchor),
            host.view.rightAnchor.constraint(equalTo:view.rightAnchor),
            host.view.bottomAnchor.constraint(equalTo:view.bottomAnchor)
        ])
        host.didMove(toParent:self)
    }

    /// Keep the glass and selection lens inside the control. The journal and
    /// map continue to the bottom edge without a second full-width material.
    private func installWorkspaceTabs() {
        let pages = OxygenTab.allCases
        let tabs = GlassTabs(pages.map(\.title), identifiers: pages.map { "health.tab." + $0.rawValue })
        tabs.accessibilityIdentifier = "health.tabs"
        tabs.isHidden = true
        tabs.changed = { [weak self] index in
            guard pages.indices.contains(index) else { return }
            self?.settings.current = pages[index]
        }
        settings.selectTab = { [weak tabs] tab in
            guard let tabs, let index = pages.firstIndex(of: tab), index != tabs.selected else { return }
            tabs.select(index, animated: true)
            TouchFeedback.shared.play(.tab)
        }
        self.tabs = tabs
        view.install(tabs)
        let safe = view.safeAreaLayoutGuide
        let center = tabs.centerYAnchor.constraint(equalTo: safe.bottomAnchor)
        center.priority = UILayoutPriority(999)
        tabCenter = center
        // GlassTabs insets its hit lane four points on either edge.
        tabs.setContentHuggingPriority(.defaultHigh, for: .vertical)
        let preferred = tabs.widthAnchor.constraint(greaterThanOrEqualToConstant: 366)
        preferred.priority = .defaultHigh
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        NSLayoutConstraint.activate([
            center, preferred,
            tabs.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            tabs.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -24),
            tabs.heightAnchor.constraint(greaterThanOrEqualToConstant: TideTheme.hit + 8),
            tabs.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -8)
        ])
    }
}

enum OxygenTab: String, CaseIterable {
    case today, water, meals, places
    var title:String { healthText(rawValue) }
    var icon:String {
        switch self {
        case .today: "sun.max"
        case .water: "drop"
        case .meals: "fork.knife"
        case .places: "map"
        }
    }
}

@MainActor @Observable private final class HealthPresentation {
    var width: CGFloat?
    var current = OxygenTab.today
    var selectTab: ((OxygenTab) -> Void)?
    var available = false
    var locateRevision = 0
    var locating: ((Bool) -> Void)?
    var gutter: CGFloat = 20
    var presented = false
    var mapVisible: ((Bool) -> Void)?
    var setAvailable: ((Bool) -> Void)?
}

private struct HealthJournal: View {
    @Bindable var settings: HealthPresentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query private var profiles:[HealthProfile]
    @State private var calendar = CalendarViewModel()
    @State private var maps = MapsViewModel()
    @State private var profile = ProfileViewModel()
    @State private var today = Date.now
    @Environment(\.scenePhase) private var phase

    @ViewBuilder private func page(_ tab:OxygenTab,_ actions:MealLogHandlers) -> some View {
        switch tab {
        case .today: TodayView(viewModel:calendar,log:actions) { settings.current = $0 }.journalEntry()
        case .water: WaterView().journalEntry()
        case .meals: CalendarView(viewModel:calendar,log:actions).journalEntry()
        case .places: MapsView(viewModel: maps, controlInset: settings.gutter, locateRevision: settings.locateRevision, locating: settings.locating)
        }
    }

    var body:some View {
        if profiles.first?.hasCompletedOnboarding == true {
            MealLogHost(viewModel:calendar) { actions in
                ZStack {
                    page(settings.current, actions)
                        .id(settings.current)
                        .transition(.opacity)
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: settings.current)
                // Keep the canvas behind the transparent safe area during tab changes.
                // The map still paints over the entire canvas, including the status bar.
                .background { OxygenAtmosphereBackground() }
                .onChange(of: settings.current, initial: true) { _, page in
                    settings.mapVisible?(page == .places)
                    settings.selectTab?(page)
                }
                .environment(\.journalWidth, settings.width)
                .environment(\.journalDay, today)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                    today = .now
                }
                .onChange(of: phase) { _, phase in if phase == .active { today = .now } }
                .sheet(isPresented: $settings.presented) {
                    ProfileView(viewModel:profile)
                        .environment(\.journalWidth, nil)
                        .presentationDragIndicator(.visible)
                }
                .onAppear { settings.setAvailable?(true); TouchFeedback.shared.prepare() }
            }
            .task { DietLibrary.shared.reloadFromStoreAndPublish() }
        } else {
            OnboardingView()
                .environment(\.journalWidth, settings.width)
                .onAppear { settings.mapVisible?(false); settings.setAvailable?(false) }
        }
    }
}

private extension View {
    // UIKit has already reserved both horizontal edges for the sidebar and rail.
    func journalEntry() -> some View {
        ignoresSafeArea(.container, edges: .horizontal)
    }
}

extension EnvironmentValues {
    @Entry var journalWidth: CGFloat?
    @Entry var journalDay: Date = .now
}

/// Size content from the journal viewport, which already excludes the outer tab rail.
/// A nested vertical ScrollView may otherwise remove that rail for a second time.
struct JournalScroll<Content: View>: View {
    @Environment(\.journalWidth) private var journalWidth
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                content().frame(width: journalWidth ?? viewport.size.width)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.soft,for:.vertical)
        }
    }
}

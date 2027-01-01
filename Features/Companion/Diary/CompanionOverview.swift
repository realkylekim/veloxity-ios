import SwiftUI

/// Her pages. The live stage stays where it is and becomes the top of them, so
/// opening one is a change of camera and never a second screen. Without a
/// stage (a preview or a test) a still stands in for her.
struct CompanionOverview: View {
    enum Route: Hashable { case overview, profile, page(UUID?) }

    let look: CompanionCharacter
    @ObservedObject var store: CompanionDiaryStore
    var bond: CompanionBond?
    var visit = 0
    var layout: CompanionStageLayout?
    var close: () -> Void = {}
    var talk: () -> Void = {}
    var chooseCharacter: () -> Void = {}
    @State private var route = Route.overview
    @State private var scroll: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction

    init(look: CompanionCharacter, store: CompanionDiaryStore = .shared, bond: CompanionBond? = nil, route: Route = .overview,
         visit: Int = 0, layout: CompanionStageLayout? = nil, close: @escaping () -> Void = {}, talk: @escaping () -> Void = {}, chooseCharacter: @escaping () -> Void = {}) {
        self.look = look
        self.store = store
        self.bond = bond
        self.visit = visit
        self.layout = layout
        self.close = close
        self.talk = talk
        self.chooseCharacter = chooseCharacter
        _route = State(initialValue: route)
    }

    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.46, bounce: 0.06) }

    var body: some View {
        GeometryReader { proxy in
            let screen = proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
            let stage = layout ?? CompanionStageLayout(proxy, rail: nil, direction: direction)
            ZStack(alignment: .top) {
                if bond == nil { CompanionNight() }
                if let side = stage.controls {
                    HStack(spacing: 0) {
                        portrait.frame(width: stage.portraitWidth)
                        pages(height: screen, split: true)
                            .frame(width: stage.readingWidth)
                            .padding(.top, 12)
                    }
                    .padding(stage.rightEdge, stage.inset)
                    // The pages keep their actions above the home indicator. Only the two
                    // scrolling columns can continue all the way to the glass edge.
                    .ignoresSafeArea(.container, edges: route == .overview || route == .profile ? .bottom : [])
                    CompanionRailButtons(rail: side) {
                        backButton
                        more
                    }
                } else {
                    pages(height: screen, split: false)
                    bar.padding(.horizontal, stage.gutter).padding(.top, 6)
                }
            }
            .overlay(alignment: .leading) {
                // The edge of the glass goes back, as it does everywhere else.
                Color.clear.frame(width: 20).contentShape(.rect).accessibilityHidden(true)
                    .gesture(DragGesture(minimumDistance: 12).onEnded { if $0.translation.width > 60 || $0.predictedEndTranslation.width > 160 { back() } })
            }
        }
        .tint(.white).foregroundStyle(.white).environment(\.colorScheme, .dark)
        .onAppear { settle(); bond?.film.prepare(look) }
        .onDisappear { bond?.film.close() }
        .onChange(of: visit) {
            // Opened again before it had finished closing: start from the top, with the camera on her.
            route = .overview
            settle()
            bond?.film.prepare(look)
        }
        .onChange(of: look) { bond?.film.prepare(look) }
        .onChange(of: route) { bond?.film.stop(); settle() }
        .onChange(of: store.entries(for: look).first?.mood) { settle() }
        .accessibilityAction(.escape) { back() }
    }

    /// In wide windows the portrait remains live next to the journal. Only the
    /// reading column scrolls, so a long entry never pushes her off screen.
    private var portrait: some View {
        Group {
            if bond == nil {
                CompanionStill(look: look, kind: .cutout)
                    .mask { LinearGradient(stops: [.init(color: .black, location: 0.68), .init(color: .clear, location: 0.99)], startPoint: .top, endPoint: .bottom) }
            } else { Color.clear }
        }
        .contentShape(.rect)
        .onTapGesture { TouchFeedback.shared.play(.detent); touch() }
        .accessibilityElement().modifier(CompanionFilmTouch(film: bond?.film, name: look.name)).accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("companion.portrait")
    }

    private func pages(height: CGFloat, split: Bool) -> some View {
        ZStack(alignment: .top) {
            CompanionHome(look: look, store: store, live: bond != nil, film: bond?.film, height: height, split: split,
                          scrolled: follow, tap: touch, open: go, talk: talk)
                .opacity(route == .overview ? 1 : 0)
                .offset(x: route == .overview || reduceMotion ? 0 : -46)
                .allowsHitTesting(route == .overview).accessibilityHidden(route != .overview)
            switch route {
            case .overview: EmptyView()
            case .profile:
                CompanionProfilePage(look: look, live: bond != nil, film: bond?.film, height: height, split: split,
                                     scrolled: follow, tap: touch)
                    .transition(arrival)
            case .page(let id):
                CompanionDiaryPage(look: look, store: store, selected: id, height: height, split: split, talk: talk)
                    .transition(arrival)
            }
        }
    }

    private var arrival: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .offset(x: 54).combined(with: .opacity), removal: .offset(x: 54).combined(with: .opacity))
    }

    private var backButton: some View {
        Button(action: back) {
            PressedIcon("chevron.backward").font(.face(size: 19, weight: .semibold)).frame(width: 46, height: 46).contentShape(.circle)
        }
        .buttonStyle(.plain).glassEffect(.regular.tint(.black.opacity(0.18)).interactive(!reduceMotion), in: .circle)
        .accessibilityLabel(companionText("companion.overview.back"))
        .accessibilityIdentifier("companion.overview.back")
    }

    private var more: some View {
        Menu {
            if route != .profile {
                Button(companionText("companion.profile.title"), icon: "person.crop.circle") { go(.profile) }
            }
            Button(companionText("companion.characters"), icon: "person.2") { chooseCharacter() }
                .accessibilityIdentifier("companion.overview.characters")
        } label: {
            PressedIcon("ellipsis").font(.face(size: 19, weight: .semibold)).frame(width: 46, height: 46).contentShape(.circle)
        }
        .buttonStyle(.plain).glassEffect(.regular.tint(.black.opacity(0.18)).interactive(!reduceMotion), in: .circle)
        .accessibilityLabel(companionText("companion.options"))
        .accessibilityIdentifier("companion.overview.more")
    }

    private var bar: some View {
        HStack {
            backButton
            Spacer()
            more
        }
        .overlay {
            // The name gives way to the page once something scrolls under it.
            CompanionFilmCurtain(film: bond?.film) {
                Text(verbatim: "companion").font(.system(size: 20, weight: .semibold).width(.expanded))
                    .shadow(color: .black.opacity(0.4), radius: 8)
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
            .accessibilityHidden(true).allowsHitTesting(false)
        }
    }

    /// Touching the picture ends the film. Touching her gets an answer.
    private func touch() {
        guard let bond else { return }
        if bond.film.isOpen { bond.film.stop() } else { bond.poke() }
    }

    private func go(_ next: Route) {
        TouchFeedback.shared.play(.detent)
        withAnimation(motion) { route = next }
    }

    private func back() {
        guard route != .overview else { close(); return }
        withAnimation(motion) { route = .overview }
    }

    private func follow(_ from: Route, _ amount: CGFloat) {
        if from == .overview { scroll = amount }
        if from == route { bond?.scroll = Float(amount) }
    }

    private func settle() {
        guard let bond else { return }
        bond.wear(store.entries(for: look).first?.feeling?.light ?? .resting)
        switch route {
        case .overview: bond.shot = .overview; bond.scroll = Float(scroll)
        case .profile: bond.shot = .profile; bond.scroll = 0
        case .page: bond.shot = .page; bond.scroll = 0
        }
    }

    static func relative(_ entry: CompanionDiaryEntry, now: Date = .now, calendar: Calendar = .current) -> String {
        // Compare whole days, so an entry from late last night is "yesterday".
        let date = CompanionDay.date(entry.day, calendar: calendar) ?? entry.date
        let today = CompanionDay.date(CompanionDay.key(now, calendar: calendar), calendar: calendar) ?? now
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .full
        formatter.formattingContext = .beginningOfSentence
        formatter.locale = companionLocale
        let days = calendar.dateComponents([.day], from: today, to: date).day ?? 0
        return formatter.localizedString(from: DateComponents(day: days))
    }
}

/// Days together, her diary, and what she has kept.
private struct CompanionHome: View {
    let look: CompanionCharacter
    @ObservedObject var store: CompanionDiaryStore
    let live: Bool
    let film: CompanionFilm?
    let height: CGFloat
    let split: Bool
    let scrolled: (CompanionOverview.Route, CGFloat) -> Void
    let tap: () -> Void
    let open: (CompanionOverview.Route) -> Void
    let talk: () -> Void
    @State private var page: UUID?
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var entries: [CompanionDiaryEntry] { store.entries(for: look) }
    private var days: Set<String> { store.days(for: look) }

    var body: some View {
        ScrollView {
            VStack(spacing: split ? 20 : 30) {
                if split {
                    VStack(alignment: .leading, spacing: 12) {
                        namePlate
                        profileButton
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, CompanionPage.margin)
                    .padding(.top, min(100, height * 0.06))
                } else { portrait }
                stats
                CompanionWeekStrip(days: days, entries: Set(entries.map(\.day))).padding(.top, 2)
                diary
                CompanionMemories(look: look, store: store)
            }
            .frame(maxWidth: 680).frame(maxWidth: .infinity)
            .padding(.bottom, split ? 96 : 64)
            .background { CompanionTopStop() }
        }
        .modifier(CompanionPageFollow(height: height, split: split) { scrolled(.overview, $0) })
        // Scope this to the overview scroll view. On the shared stage it would
        // replace the identifiers of the profile and diary as they appear.
        .accessibilityIdentifier("companion.overview")
    }

    private var portrait: some View {
        VStack(alignment: .leading, spacing: 16) {
            ZStack(alignment: .bottomLeading) {
                Group {
                    if live { Color.clear }
                    else {
                        CompanionStill(look: look, kind: .cutout)
                            .mask { LinearGradient(stops: [.init(color: .black, location: 0.7), .init(color: .clear, location: 0.98)], startPoint: .top, endPoint: .bottom) }
                            .padding(.top, 96)
                    }
                }
                .contentShape(.rect)
                .onTapGesture { TouchFeedback.shared.play(.detent); tap() }
                .accessibilityElement().modifier(CompanionFilmTouch(film: film, name: look.name)).accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("companion.portrait")
                namePlate
            }
            .frame(height: height * 0.468)
            profileButton
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, CompanionPage.margin)
    }

    private var namePlate: some View {
        CompanionNamePlate(film: film) {
            Text(verbatim: look.name)
                .font(CompanionPage.display(split ? 54 : 64)).tracking(-2).lineLimit(1).minimumScaleFactor(0.5)
                .shadow(color: .black.opacity(0.5), radius: 12, y: 2)
                .accessibilityHidden(!split).accessibilityAddTraits(.isHeader)
        }
    }

    private var profileButton: some View {
        Button { open(.profile) } label: {
            HStack(spacing: 6) {
                Text(companionText("companion.profile.open"))
                PressedIcon("chevron.forward").font(.face(.caption,.semibold))
            }
            .font(.face(.subheadline,.medium)).padding(.horizontal, 14).frame(minHeight: 44)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain).glassEffect(.regular.tint(.black.opacity(0.2)).interactive(!reduceMotion), in: .capsule)
        .accessibilityIdentifier("companion.overview.profile")
    }

    private var stats: some View {
        let together = CompanionDay.together(days, calendar: calendar)
        let streak = CompanionDay.streak(days, calendar: calendar)
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            stat(together, "companion.days.together", id: "companion.stat.together").frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                Image(icon: "flame.fill").font(.face(size: 38))
                    .foregroundStyle(streak > 0 ? CompanionPage.flame : .white.opacity(0.2))
                    .shadow(color: CompanionPage.flame.opacity(streak > 0 ? 0.85 : 0), radius: 26)
                    .accessibilityHidden(true)
                stat(streak, "companion.days.streak", id: "companion.stat.streak")
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, CompanionPage.margin)
    }

    private func stat(_ value: Int, _ key: String, id: String) -> some View {
        HStack(spacing: 11) {
            Text(value, format: .number).font(CompanionPage.display(40, relativeTo: .title)).monospacedDigit()
            Text(companionText(key + (value == 1 ? ".one" : ".other")))
                .font(.face(.subheadline,.medium)).lineSpacing(-1).lineLimit(2)
                .frame(maxWidth: 92, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine).accessibilityIdentifier(id)
    }

    @ViewBuilder private var diary: some View {
        if entries.isEmpty {
            CompanionBlankPage(look: look, talk: talk) { open(.page(nil)) }
                .padding(.horizontal, CompanionPage.margin)
        } else {
            let index = entries.firstIndex { $0.id == page } ?? 0
            VStack(spacing: 22) {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(entries) { entry in
                            CompanionDiaryCard(entry: entry, look: look, store: store) { open(.page(entry.id)) }
                                .padding(.horizontal, CompanionPage.margin)
                                .containerRelativeFrame(.horizontal)
                                .scrollTransition(.interactive, axis: .horizontal) { [reduceMotion] view, phase in
                                    view.rotationEffect(.degrees(reduceMotion ? 0 : phase.value * 4))
                                        .scaleEffect(reduceMotion ? 1 : 1 - abs(phase.value) * 0.06)
                                }
                        }
                    }.scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging).scrollPosition(id: $page)
                .scrollIndicators(.hidden).scrollClipDisabled()
                if entries.count > 1 { CompanionPageDots(count: entries.count, index: index) }
            }
        }
    }
}

/// Reports how far a page has moved, and lets it dissolve under the top bar
/// so that she can stand behind it.
struct CompanionPageFollow: ViewModifier {
    let height: CGFloat
    var split = false
    let moved: (CGFloat) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scrollIndicators(.hidden)
            .ignoresSafeArea(edges: split ? [] : .top)
            .onScrollGeometryChange(for: CGFloat.self) { max(0, $0.contentOffset.y) } action: { [height] _, y in moved(y / max(1, height)) }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(stops: [.init(color: .clear, location: split ? 0.42 : 0.74), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
                        .frame(height: split ? 16 : min(156, max(100, height * 0.17)))
                    Color.black
                    if split {
                        LinearGradient(stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black.opacity(0.83), location: 0.28),
                            .init(color: .black.opacity(0.18), location: 0.77),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                        .frame(height: 48)
                    }
                }.ignoresSafeArea(edges: split ? [] : .all)
            }
    }
}

/// A page ends at its top edge. Pulling past it would show an empty stage, so
/// only the far end keeps its bounce.
struct CompanionTopStop: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
        private var watch: NSKeyValueObservation?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            isUserInteractionEnabled = false
            watch = nil
            var parent = superview
            while let view = parent, !(view is UIScrollView) { parent = view.superview }
            guard window != nil, let scroll = parent as? UIScrollView else { return }
            scroll.bounces = false
            watch = scroll.observe(\.contentOffset) { scroll, _ in
                MainActor.assumeIsolated {
                    let end = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
                    let bounces = end > 0 && scroll.contentOffset.y > end * 0.5
                    if scroll.bounces != bounces { scroll.bounces = bounces }
                }
            }
        }
    }
}

/// The language the app is running in, which can differ from the region format.
var companionLocale: Locale { Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en") }

/// Press feedback without a gesture of its own, so scrolling always wins.
struct CompanionPaperPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.78 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Dark glass over the stage. Solid where the system asks for less.
struct CompanionCard: ViewModifier {
    let radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var plain
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if plain || contrast == .increased {
            content.background(CompanionPage.card, in: .rect(cornerRadius: radius))
                .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(.white.opacity(0.2)) }
        } else {
            content.glassEffect(.regular.tint(CompanionPage.card.opacity(0.62)), in: .rect(cornerRadius: radius))
        }
    }
}

struct CompanionDiaryHeading: View {
    let leading: String?
    let character: CompanionCharacter
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { date; Spacer(minLength: 0); author }
            VStack(alignment: .leading, spacing: 4) { date; author }
        }.font(.subheadline)
    }
    @ViewBuilder private var date: some View {
        if let leading { Text(verbatim: leading).fontWeight(.semibold).fixedSize() }
    }
    private var author: some View {
        HStack(spacing: 5) {
            Text(CompanionPage.diaryLabel(character)).fixedSize()
            Image(icon: "pencil.and.scribble").accessibilityHidden(true)
        }.foregroundStyle(.white.opacity(0.5))
    }
}

/// This calendar week. Bright days have a real conversation, and a filled
/// circle marks a day the character wrote about.
struct CompanionWeekStrip: View {
    let days: Set<String>
    let entries: Set<String>
    var now = Date()
    @Environment(\.calendar) private var calendar

    var body: some View {
        HStack(spacing: 0) {
            ForEach(CompanionDay.week(of: now, calendar: calendar), id: \.self) { date in
                let key = CompanionDay.key(date, calendar: calendar)
                let active = days.contains(key), today = calendar.isDate(date, inSameDayAs: now)
                VStack(spacing: 10) {
                    Text(today ? companionText("companion.today") : date.formatted(.dateTime.weekday(.narrow).locale(companionLocale)))
                        .font(.face(.caption2,.semibold)).foregroundStyle(.white.opacity(today ? 1 : active ? 0.62 : 0.3))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text(date, format: .dateTime.day())
                        .font(.face(.title3,.bold)).monospacedDigit()
                        .foregroundStyle(.white.opacity(active || today ? 1 : 0.32))
                        .frame(width: 42, height: 42)
                        .background { if entries.contains(key) { Circle().fill(.white.opacity(0.14)) } }
                        .overlay(alignment: .bottomTrailing) {
                            if today && active {
                                Image(icon: "flame.fill").font(.face(size: 13))
                                    .foregroundStyle(CompanionPage.flame).offset(x: -1, y: -5)
                            }
                        }
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(date.formatted(.dateTime.weekday(.wide).day().month().locale(companionLocale)))
                .accessibilityValue(active ? companionText("companion.days.talked") : "")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, 10)
        .accessibilityIdentifier("companion.week")
    }
}

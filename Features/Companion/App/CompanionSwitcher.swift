import SwiftUI

/// Where the thumb goes while a finger moves it.
enum SwitcherTrack {
    /// Past the last option the thumb follows ever less, up to `reach`.
    static func rubber(_ distance: CGFloat, reach: CGFloat = 15) -> CGFloat {
        let pull = abs(distance)
        return (1 - 1 / (pull * 0.55 / reach + 1)) * reach * (distance < 0 ? -1 : 1)
    }

    static func center(_ x: CGFloat, in frames: [CGRect]) -> CGFloat {
        guard let low = frames.map(\.midX).min(), let high = frames.map(\.midX).max() else { return x }
        if x < low { return low + rubber(x - low) }
        if x > high { return high + rubber(x - high) }
        return x
    }

    static func nearest(_ x: CGFloat, in frames: [CGRect]) -> Int? {
        frames.indices.min { abs(frames[$0].midX - x) < abs(frames[$1].midX - x) }
    }

    /// Options differ in width. Between two of them the thumb has a width between theirs.
    static func width(at x: CGFloat, in frames: [CGRect]) -> CGFloat {
        let order = frames.sorted { $0.midX < $1.midX }
        guard let first = order.first, let last = order.last else { return 0 }
        if x <= first.midX { return first.width }
        if x >= last.midX { return last.width }
        for (a, b) in zip(order, order.dropFirst()) where x <= b.midX {
            let t = (x - a.midX) / max(1, b.midX - a.midX)
            return a.width + (b.width - a.width) * t
        }
        return last.width
    }
}

/// A glass lens behind the options. Its two edges move on springs of their own,
/// so it stretches towards where it is going and settles when it arrives.
struct CompanionSwitcher: View {
    @ObservedObject var m: CompanionExperience
    let compact: Bool
    let styling: Bool
    let touched: () -> Void
    let choose: (CompanionCharacter) -> Void
    let dress: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var frames: [CompanionCharacter: CGRect] = [:]
    @State private var left: CGFloat = 0
    @State private var right: CGFloat = 0
    @State private var placed = false
    /// The option under the thumb during a drag.
    @State private var hovered: CompanionCharacter?
    @State private var grip: CGFloat?

    private let characters = CompanionCharacter.roster
    private var current: CompanionCharacter { hovered ?? m.character.identity }
    private var slots: [CGRect] { characters.compactMap { frames[$0] } }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) { ForEach(characters) { option($0, compact: compact) } }
                .fixedSize(horizontal: true, vertical: false)
                .modifier(Track(thumb: thumb))
                .highPriorityGesture(scrub)
            // Too many, or type too large, to fit. Here a drag scrolls instead.
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 2) { ForEach(characters) { option($0, compact: true).id($0) } }
                        .modifier(Track(thumb: thumb))
                        .padding(.horizontal, 22)
                }
                .scrollIndicators(.hidden)
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 21)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 21)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .onAppear { reader.scrollTo(m.character.identity, anchor: .center) }
                .onChange(of: m.character.identity) { _, next in
                    withAnimation(.smooth(duration: 0.32)) { reader.scrollTo(next, anchor: .center) }
                }
            }
        }
        .padding(5)
        .glassEffect(CompanionGlass.surface(bright: false, interactive: false), in: .capsule)
        .onChange(of: m.character.identity) { _, next in if grip == nil { settle(on: next) } }
    }

    private var thumb: Thumb {
        Thumb(left: left, right: right, rest: SwitcherTrack.width(at: (left + right) / 2, in: slots),
              held: grip != nil, plain: reduceTransparency, still: reduceMotion, shown: placed)
    }

    private struct Track: ViewModifier {
        let thumb: Thumb
        func body(content: Content) -> some View {
            content
                // Under the labels, which stay sharp while the glass bends the scene.
                // Frames are physical, so this layer is not mirrored.
                .background { thumb.environment(\.layoutDirection, .leftToRight).allowsHitTesting(false) }
                .coordinateSpace(.named("companion.switcher"))
        }
    }

    private struct Thumb: View, Animatable {
        var left, right: CGFloat
        var rest: CGFloat
        var held: Bool
        let plain, still, shown: Bool

        var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
            get { .init(.init(left, right), rest) }
            set { left = newValue.first.first; right = newValue.first.second; rest = newValue.second }
        }

        var body: some View {
            GeometryReader { proxy in
                let width = max(1, right - left)
                // Glass keeps its volume: longer means thinner, squeezed means taller.
                let squash = still ? 1 : min(1.07, max(0.86, 1 - (width / max(1, rest) - 1) * 0.42))
                let height = proxy.size.height * squash
                surface
                    .overlay {
                        Capsule().strokeBorder(
                            LinearGradient(stops: [.init(color: .white.opacity(0.72), location: 0),
                                                   .init(color: .white.opacity(0.12), location: 0.34),
                                                   .init(color: .white.opacity(0.06), location: 0.66),
                                                   .init(color: .white.opacity(0.42), location: 1)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.9)
                    }
                    .frame(width: width, height: height)
                    .scaleEffect(held && !still ? 1.045 : 1)
                    .position(x: (left + right) / 2, y: proxy.size.height / 2)
                    .opacity(shown ? 1 : 0)
            }
            .accessibilityHidden(true)
        }

        @ViewBuilder private var surface: some View {
            if plain { Capsule().fill(.white.opacity(0.26)) }
            else {
                Color.clear.contentShape(.capsule)
                    .glassEffect(.clear.tint(.white.opacity(0.09)), in: .capsule)
            }
        }
    }

    // MARK: Motion

    private func settle(on target: CompanionCharacter, from start: CGFloat? = nil) {
        guard let frame = frames[target] else { return }
        guard placed else {
            left = frame.minX; right = frame.maxX; placed = true
            return
        }
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.14)) { left = frame.minX; right = frame.maxX }
            return
        }
        // The leading edge sets off first and the trailing one catches up.
        let forward = frame.midX >= (start ?? (left + right) / 2)
        let lead = Animation.spring(response: 0.31, dampingFraction: 0.76)
        let trail = Animation.spring(response: 0.46, dampingFraction: 0.72)
        withAnimation(forward ? trail : lead) { left = frame.minX }
        withAnimation(forward ? lead : trail) { right = frame.maxX }
    }

    private func follow(_ x: CGFloat) {
        let center = SwitcherTrack.center(x, in: slots), half = SwitcherTrack.width(at: center, in: slots) / 2
        let forward = center >= (left + right) / 2
        if reduceMotion { left = center - half; right = center + half; return }
        let near = Animation.interactiveSpring(response: 0.10, dampingFraction: 0.86)
        let far = Animation.interactiveSpring(response: 0.24, dampingFraction: 0.82)
        withAnimation(forward ? far : near) { left = center - half }
        withAnimation(forward ? near : far) { right = center + half }
    }

    private var scrub: some Gesture {
        DragGesture(minimumDistance: 7, coordinateSpace: .named("companion.switcher"))
            .onChanged { drag in
                guard !slots.isEmpty else { return }
                if grip == nil {
                    // Picked up where it was touched. Elsewhere it comes to the finger.
                    let start = drag.startLocation.x
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.7)) {
                        grip = (left...max(left, right)).contains(start) ? start - (left + right) / 2 : 0
                    }
                    hovered = m.character.identity
                }
                let x = drag.location.x - (grip ?? 0)
                follow(x)
                if let index = SwitcherTrack.nearest(x, in: slots), characters[index] != hovered {
                    withAnimation(.easeOut(duration: 0.16)) { hovered = characters[index] }
                    touched()
                }
            }
            .onEnded { drag in
                let offset = grip ?? 0
                // Momentum may carry a flick one option further, never across all of them.
                let x = drag.location.x - offset, throwing = max(-46, min(46, drag.predictedEndLocation.x - drag.location.x))
                let target = SwitcherTrack.nearest(x + throwing, in: slots).map { characters[$0] } ?? m.character.identity
                if target != hovered { touched() }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { grip = nil }
                settle(on: target, from: x)
                withAnimation(.easeOut(duration: 0.16)) { hovered = nil }
                if target != m.character.identity { choose(target) }
            }
    }

    // MARK: Options

    private func option(_ item: CompanionCharacter, compact: Bool) -> some View {
        let selected = item == m.character.identity, lit = item == current
        let look = selected ? m.character : m.preferredLook(for: item)
        let menu = selected && item.appearances.count > 1
        let diameter: CGFloat = compact ? 36 : 44
        return Button {
            touched()
            if menu && m.ready { dress() } else if !selected || !m.ready { choose(item) }
        } label: {
            HStack(spacing: 8) {
                CompanionAvatar(look: look, active: selected, feed: m.portrait)
                    .frame(width: diameter, height: diameter).clipShape(.circle)
                    .visualEffect { content, proxy in
                        let bounds = proxy.bounds(of: .scrollView(axis: .horizontal)) ?? CGRect(origin: .zero, size: proxy.size)
                        let distance = min(-bounds.minX, bounds.maxX - proxy.size.width)
                        return content.layerEffect(
                            ShaderLibrary.companionAvatarEdge(.float2(Float(bounds.minX), Float(bounds.maxX))),
                            maxSampleOffset: CGSize(width: 10, height: 10), isEnabled: distance < 22 && bounds.width > 54)
                    }
                    .overlay { Circle().strokeBorder(.white.opacity(lit ? 0.85 : 0.34), lineWidth: 1.3) }
                Text(verbatim: item.name).font(.face(.subheadline,.semibold))
                    .fixedSize(horizontal: true, vertical: true)
                    .opacity(lit ? 1 : 0.78)
                // Always in place, so the options never shift sideways.
                if item.appearances.count > 1 {
                    CompanionGlyph(.looks, active: styling).frame(width: 15, height: 17).opacity(menu ? 1 : 0.32)
                }
            }
            .padding(.leading, 5).padding(.trailing, 14).padding(.vertical, 5)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("companion.switcher")) } action: { frame in
            frames[item] = frame
            if item == m.character.identity, grip == nil { settle(on: item) }
        }
        .accessibilityLabel(menu ? item.name + ", " + companionText("companion.appearance") : item.name)
        .accessibilityValue(menu ? look.label : "")
        .accessibilityIdentifier("companion.character." + item.id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

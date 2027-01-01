import AVFoundation
import CoreHaptics
import PhotosUI
import SwiftUI
import UIKit

struct CompanionView: View {
    private let onClose: (() -> Void)?
    #if !COMPANION_STANDALONE
    private let screen: CompanionScreen?
    #endif
    @StateObject private var m: CompanionExperience
    @Environment(\.layoutDirection) private var direction
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var editing: Bool
    @State private var graphics = CompanionGraphics()
    @State private var expanded = false
    @State private var dimmed = false
    @State private var interaction = 0
    @State private var headerInk = SIMD3<Int32>.zero
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var stageHeight: CGFloat = 1
    #if !COMPANION_STANDALONE
    let media = MediaSelection()
    #endif
    @State private var photoItem: PhotosPickerItem?
    @State private var cameraOpen = false
    @State private var requestingCamera = false
    @State private var awaitingCameraActivation = false
    @State private var cameraResult: Data?
    @State private var attachmentFrame = CompanionMenuFrame()
    @State private var attachmentMenu = false
    @Namespace private var captureTransition
    #if !COMPANION_STANDALONE
    @State private var showingOverview = false
    /// Counts openings. A page reopened while it is still leaving never appears again by itself.
    @State private var visit = 0
    @State private var loadedPacks: Set<ModelPack> = []
    @StateObject private var live = CompanionLive()
    @ObservedObject private var messages = CompanionMessages.shared
    #endif
    @State private var confirmingOnline = false
    @State private var selectedShot: CompanionLens.Shot? = .home
    @AppStorage("companion.graphics.showLivePerformance") private var showPerformance = false
    @State private var popover: CompanionDestination?
    @State private var unsaved = false
    private var paged: Bool { popover?.isPage == true }
    private var centered: Bool {
        #if COMPANION_STANDALONE
        false
        #else
        m.floating || live.isOpen
        #endif
    }

    /// Only the stage itself is on show, under her pages or in the small window.
    private var covered: Bool {
        #if COMPANION_STANDALONE
        false
        #else
        showingOverview || m.floating || live.isOpen
        #endif
    }
    #if !COMPANION_STANDALONE
    private var firstRoute: CompanionOverview.Route {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-companion-profile") { return .profile }
        if arguments.contains("-companion-page") { return .page(CompanionDiaryStore.shared.entries(for: m.character).first?.id) }
        #endif
        return .overview
    }
    private func leaveOverview() {
        guard showingOverview else { return }
        m.bond.shot = .stage
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.4, bounce: 0.02)) { showingOverview = false }
    }
    #endif
    @State private var pickerHeight: CGFloat = 64
    /// The status side of an unfolded Duo, in the coordinates of the window.
    @State private var rail: CompanionRail?

    init(onClose: (() -> Void)? = nil, persona: YunaPersona = .init(),
         deviceReply: CompanionExperience.DeviceReply? = nil, guided: Bool = false,
         remote: CompanionExperience.RemoteReply? = nil, localAllowed: Bool = true,
         deviceSpeech: CompanionExperience.DeviceSpeech? = nil, dialogue: CompanionExperience.Dialogue? = nil) {
        self.onClose = onClose
        #if !COMPANION_STANDALONE
        self.screen = nil
        #endif
        _m = StateObject(wrappedValue: CompanionExperience(persona: persona, deviceReply: deviceReply, guided: guided,
            remote: remote, localAllowed: localAllowed, deviceSpeech: deviceSpeech, dialogue: dialogue))
    }

    #if !COMPANION_STANDALONE
    init(onClose: @escaping () -> Void, persona: YunaPersona, deviceReply: CompanionExperience.DeviceReply?, guided: Bool,
         remote: CompanionExperience.RemoteReply?, localAllowed: Bool, deviceSpeech: CompanionExperience.DeviceSpeech?,
         dialogue: CompanionExperience.Dialogue?, screen: CompanionScreen) {
        self.onClose = onClose
        self.screen = screen
        _m = StateObject(wrappedValue: CompanionExperience(persona: persona, deviceReply: deviceReply, guided: guided,
            remote: remote, localAllowed: localAllowed, deviceSpeech: deviceSpeech, dialogue: dialogue))
    }

    /// The small window shows only her. Whatever was open waits underneath.
    private func connectScreen() {
        guard let screen else { return }
        screen.canFloat = { m.ready && !unsaved && !m.choosingCharacter && !live.isOpen }
        screen.changed = { floating in
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.2)) { m.floating = floating }
        }
        screen.railChanged = { rail = $0 }
        rail = screen.rail
        screen.level = { [weak m] in m?.level ?? 0 }
        screen.talk = { [weak m] in
            guard let m else { return }
            switch m.phase {
            case .listening: m.mute()
            case .idle, .muted: m.listen()
            default: m.interrupt()
            }
        }
        report(m.phase)
        screen.finish = {
            m.interrupt()
            CompanionDiaryWriter.shared.settle(m.character)
        }
    }
    #endif

    #if !COMPANION_STANDALONE
    private func report(_ phase: CompanionExperience.Phase) {
        guard let screen else { return }
        switch phase {
        case .listening: screen.voice = .listening
        case .speaking: screen.voice = .speaking
        case .connecting, .reconnecting, .thinking: screen.voice = .thinking
        case .idle, .muted: screen.voice = .quiet
        }
    }
    #endif

    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.12) : .smooth(duration: 0.32) }
    private var status: String {
        switch m.phase {
        case .idle: copy("companion.idle")
        case .connecting: copy("companion.connecting")
        case .listening: copy("companion.listening")
        case .thinking: copy("companion.thinking")
        case .speaking: copy("companion.speaking")
        case .muted: copy("companion.muted")
        case .reconnecting: copy("companion.reconnecting")
        }
    }
    private func copy(_ key: String) -> String { companionText(key) }
    private var stageReady: Bool {
        #if COMPANION_STANDALONE
        true
        #else
        loadedPacks.contains(m.character.pack) || ModelStore.shared.isInstalled([m.character.pack])
        #endif
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = CompanionStageLayout(proxy, rail: rail, direction: direction)
            let usable = proxy.size.height
            let top = proxy.safeAreaInsets.top
            let height = max(stageHeight, usable + top)
            let edge = editing ? min(1, (top + usable) / max(1, height)) : 1
            let compact = usable < 490 || typeSize.isAccessibilitySize
            let gutter = layout.gutter
            let side = layout.split || CompanionSettingsSurface<EmptyView>.side(proxy.size)
            ZStack {
                #if !COMPANION_STANDALONE
                if live.isOpen { CompanionLiveBackdrop(live: live).transition(.opacity) }
                #endif
                // The first visit to a character fetches its model before the stage loads it.
                if stageReady {
                NativeCompanionPortrait(companion: m, graphics: graphics, previewing: paged && side && !layout.split,
                    previewOffset: CGSize(width: centered ? 0 : layout.lensOffset, height: paged && !side ? -0.08 : 0),
                    editing: editing, controlsOpen: covered || expanded || attachmentMenu || popover != nil || cameraOpen,
                    dockEdge: edge)
                    .id(m.revision)
                    .background(Color(red: 0.009, green: 0.010, blue: 0.014))
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        stageHeight = $0.height
                        graphics.glassRegions[0] = $0
                    }
                    #if !COMPANION_STANDALONE
                    .modifier(CompanionLiveCrop(active: live.isOpen, top: top, gutter: gutter))
                    .allowsHitTesting(!live.isOpen)
                    #endif
                    .ignoresSafeArea().accessibilityHidden(true)
                }
                if !m.ready && stageReady && m.note.isEmpty {
                    CompanionCurtain(look: m.character, progress: m.staged, raised: m.choosingCharacter && !layout.split, layout: layout)
                        .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: reduceMotion ? 0.1 : 0.16)),
                                                removal: .opacity.animation(.easeInOut(duration: reduceMotion ? 0.16 : 0.5))))
                } else if !m.ready && stageReady {
                    Text(m.note).font(.footnote).padding(20)
                }
                #if !COMPANION_STANDALONE
                if !stageReady {
                    CompanionLoading(look: m.character, packs: [m.character.pack], raised: m.choosingCharacter && !layout.split, layout: layout) { loadedPacks.insert(m.character.pack) }
                        .id(m.character)
                }
                #endif
                if !paged && !covered {
                    protection(split: layout.split)
                    dock(layout, compact: compact)
                        .opacity(layout.split && popover == .menu ? 0 : 1)
                        .accessibilityHidden(popover != nil)
                        .padding(.bottom, editing ? 6 : layout.split ? 24 : m.choosingCharacter ? 12 : proxy.safeAreaInsets.bottom > 0 ? 5 : 10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: layout.split ? .bottomTrailing : .bottom)
                        .padding(layout.rightEdge, layout.inset)
                        .transition(.opacity)
                }
                Group {
                    if let side = layout.controls {
                        sideControls(side, layout: layout)
                    } else {
                        controls(gutter: gutter)
                    }
                }
                .opacity(paged || covered ? 0 : 1)
                .allowsHitTesting(!paged && !covered)
                .accessibilityHidden(paged || covered)
                settingsSurface(layout: layout)
                #if !COMPANION_STANDALONE
                if live.isOpen {
                    CompanionLiveHUD(live: live, m: m, top: top, gutter: gutter, close: endLive).transition(.opacity).zIndex(3)
                }
                if showingOverview && !m.floating {
                    CompanionOverview(look: m.character, bond: m.bond, route: firstRoute, visit: visit, layout: layout, close: { leaveOverview() },
                                      talk: { leaveOverview(); editing = true },
                                      chooseCharacter: { leaveOverview(); chooseCharacter() })
                        .transition(reduceMotion ? .opacity : .offset(y: 36).combined(with: .opacity))
                        .zIndex(2)
                }
                #endif
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .preferredColorScheme(.dark).tint(.white).foregroundStyle(.white)
        .onReceive(graphics.$headerInk.removeDuplicates()) { headerInk = $0 }
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: headerInk)
        .animation(motion, value: m.choosingCharacter)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: m.ready)
        .animation(motion, value: expanded)
        .animation(motion, value: dimmed)
        .animation(motion, value: m.phase)
        .onAppear {
            #if !COMPANION_STANDALONE
            connectMedia()
            connectScreen()
            #endif
            m.bond.film.quiet = { [weak m] in m?.interrupt() }
            m.lens.didTouch = {
                wake()
                editing = false
                expanded = false
                attachmentMenu = false
                if !m.active && m.ready { m.note = "" }
            }
            m.lens.didReset = { selectedShot = .home; feedback(.reset) }
            m.lens.didAdjust = { selectedShot = nil }
        }
        .onDisappear {
            #if !COMPANION_STANDALONE
            media.invalidatePending()
            #endif
            m.lens.didTouch = nil; m.lens.didReset = nil; m.lens.didAdjust = nil
            #if !COMPANION_STANDALONE
            live.close()
            #endif
            m.interrupt()
        }
        .onChange(of: scene) { _, next in
            if next == .background {
                // A page may hold an unsaved edit. Returning to the app returns to it.
                if !paged { popover = nil }
                attachmentMenu = false
                awaitingCameraActivation = false
                #if !COMPANION_STANDALONE
                live.leave()
                #endif
                m.interrupt()
            } else if next == .active && awaitingCameraActivation {
                presentCamera()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { m.interruption($0) }
        .onChange(of: editing) { _, focused in
            if focused {
                if m.phase == .listening || m.phase == .connecting || m.phase == .reconnecting { m.interrupt() }
                expanded = false
            }
            wake()
        }
        .onChange(of: m.phase) { _, phase in
            wake()
            #if !COMPANION_STANDALONE
            report(phase)
            #endif
        }
        #if DEBUG && !COMPANION_STANDALONE
        .onChange(of: m.ready) { _, ready in
            let flags = ProcessInfo.processInfo.arguments
            guard ready, !m.choosingCharacter else { return }
            if flags.contains("-companion-live") { startLive() }
            else if flags.contains(where: { ["-companion-overview", "-companion-profile", "-companion-page"].contains($0) }) { m.bond.shot = .overview; showingOverview = true }
        }
        #endif
        .onChange(of: m.choosingCharacter) { _, choosing in
            if choosing {
                #if !COMPANION_STANDALONE
                media.invalidatePending()
                #endif
                photoItem = nil
                attachmentMenu = false
            }
        }
        .task(id: interaction) {
            guard popover == nil, !attachmentMenu, !voiceOver, !typeSize.isAccessibilitySize else { return }
            try? await Task.sleep(for: .seconds(6))
            // An open framing menu is an active choice, even if the person
            // takes longer than the idle delay to read the options.
            guard !Task.isCancelled, !editing, !m.choosingCharacter, !expanded else { return }
            dimmed = true
        }
        #if COMPANION_STANDALONE
        .task(id: photoItem) {
            guard let item = photoItem else { return }
            let data = try? await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled, item == photoItem else { return }
            let jpeg = await Task.detached(priority: .userInitiated) {
                data.flatMap(CompanionCamera.thumbnail)
            }.value
            guard !Task.isCancelled, photoItem == item else { return }
            attach(jpeg)
            photoItem = nil
        }
        .fullScreenCover(isPresented: $cameraOpen, onDismiss: {
            // Keep the original camera source in the hierarchy until zoom-out finishes.
            attachmentMenu = false
            if let cameraResult { attach(cameraResult) }
            cameraResult = nil
        }) {
            let capture = CompanionCamera { result in
                cameraResult = result
                cameraOpen = false
            }
            if reduceMotion { capture }
            else { capture.navigationTransition(.zoom(sourceID: "camera", in: captureTransition)) }
        }
        #else
        .onReceive(messages.$destination.compactMap { $0 }) { target in
            m.interrupt()
            leaveOverview()
            m.choosingCharacter = true
            m.select(m.preferredLook(for: target))
            m.choosingCharacter = false
            messages.destination = nil
            withAnimation(menuMotion) { popover = .messages }
        }
        #endif
        .confirmationDialog(copy("companion.remoteNotice"), isPresented: $confirmingOnline, titleVisibility: .visible) {
            Button(copy("companion.online")) { m.switchRoute() }
        }
    }

    @ViewBuilder private func settingsSurface(layout: CompanionStageLayout) -> some View {
        if popover != nil {
            // The scene stays lit. Only the menu needs a little separation.
            Color.black.opacity(paged ? 0.001 : 0.13).ignoresSafeArea().contentShape(.rect)
                .onTapGesture { if !unsaved { dismissMenu() } }.accessibilityHidden(true)
                .transition(.opacity)
        }
        if paged && m.active {
            CompanionVoiceStop(status: status, stop: m.interrupt)
                .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        if let destination = popover {
            CompanionSettingsSurface(destination: destination, size: CGSize(width: layout.contentWidth, height: layout.size.height),
                                     gutter: layout.gutter, stage: layout, choosing: m.choosingCharacter,
                                     rosterHeight: pickerHeight, dismiss: { if !unsaved { dismissMenu() } }) { limit in
                page(destination, limit: limit)
            }
            .padding(layout.rightEdge, layout.inset)
            .zIndex(1)
        }
    }

    @ViewBuilder private func page(_ destination: CompanionDestination, limit: CGFloat) -> some View {
        switch destination {
        case .menu:
            CompanionSettingsMenu(m: m, routeLocked: photoItem != nil, open: open, dismiss: dismissMenu,
                                  goOnline: { confirmingOnline = true }, close: close)
        case .appearance:
            CompanionAppearancePage(current: m.character, feed: m.portrait,
                                    back: m.choosingCharacter ? nil : { open(.menu) }) { look in
                dismissMenu()
                if look != m.character { m.wear(look) }
            }
        case .graphics:
            CompanionGraphicsPanel(graphics: graphics, listening: m.phase == .listening, showPerformance: $showPerformance,
                                   back: { open(.menu) }, dismiss: dismissMenu)
        #if COMPANION_STANDALONE
        case .messages, .dictionary, .account: EmptyView()
        #else
        case .messages:
            CompanionMessagePanel(character: m.character.identity, limit: limit, back: { open(.menu) }, unsaved: $unsaved)
        case .dictionary:
            CompanionPronunciations(limit: limit, back: { open(.menu) }, unsaved: $unsaved)
        case .account:
            CompanionAccountPanel(limit: limit, back: { open(.menu) }, accounts: m.accounts)
        #endif
        }
    }

    private func open(_ destination: CompanionDestination) {
        feedback(.lens)
        withAnimation(menuMotion) { popover = destination }
    }

    @ViewBuilder private func protection(split: Bool) -> some View {
        if split {
            // Keep the stage continuous. Only the edge behind the words falls into shade.
            LinearGradient(stops: [.init(color: .clear, location: 0.31),
                                   .init(color: .black.opacity(m.choosingCharacter ? 0.65 : 0.46), location: 0.86)],
                           startPoint: .leading, endPoint: .trailing)
                .ignoresSafeArea().allowsHitTesting(false)
        } else if m.choosingCharacter {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                LinearGradient(colors: [.clear, .black.opacity(0.44), .black.opacity(0.76)],
                               startPoint: .top, endPoint: .bottom).frame(maxHeight: 355)
            }.ignoresSafeArea().allowsHitTesting(false)
        } else {
            conversationProtection
        }
    }

    private var conversationProtection: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0.34), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 124).ignoresSafeArea(edges: .top)
            Spacer(minLength: 0)
            LinearGradient(colors: [.clear, .black.opacity(0.13), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(maxHeight: 176).ignoresSafeArea(.container, edges: .bottom)
        }.allowsHitTesting(false)
    }

    private var menuMotion: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.39, bounce: 0.09)
    }

    private func controls(gutter: CGFloat) -> some View {
        ZStack {
            VStack(spacing: 11) {
                header
                if !m.choosingCharacter && !editing && !m.shouldersOnly && popover == nil {
                    framing.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(.horizontal, gutter)
            .padding(.top, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .transition(.opacity)
    }

    private func sideControls(_ side: CompanionRail, layout: CompanionStageLayout) -> some View {
        ZStack(alignment: .topLeading) {
            CompanionRailButtons(rail: side) {
                if onClose != nil && !m.choosingCharacter { back }
                lead
                settings
                if !m.choosingCharacter && !editing && !m.shouldersOnly && popover == nil {
                    framingButton
                }
            }
            if expanded && !editing && !m.choosingCharacter && popover == nil {
                // Give the lens choices their own proposal. A 46pt button's frame would crush
                // their labels and the material would be visible as an empty vertical strip.
                let top = min(side.top + (onClose == nil ? 108 : 162), max(8, layout.size.height - 282))
                framingChoices
                    .frame(width: min(228, layout.readingWidth - 24))
                    .padding(layout.rightEdge, layout.inset + 12)
                    .padding(.top, top)
                    .frame(width: layout.size.width, height: layout.size.height, alignment: layout.rtl ? .topLeading : .topTrailing)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.92, anchor: layout.rtl ? .leading : .trailing).combined(with: .opacity))
            }
            if showPerformance {
                CompanionPerformanceMeter(graphics: graphics).padding(.leading, layout.gutter).padding(.top, 18)
                    .padding(layout.rightEdge, layout.inset)
            }
        }
        .transition(.opacity)
    }

    private func name(wide: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(m.character.name).font(.companionSerif(wide ? 36 : 24, wide ? .largeTitle : .title2))
            if m.online {
                CompanionGlyph(.cloud).frame(width: 16, height: 16).accessibilityHidden(false).accessibilityLabel(copy("companion.online"))
            }
        }
        .lineLimit(1).minimumScaleFactor(0.68)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .shadow(color: .black.opacity(0.45), radius: 6, y: 1).accessibilityAddTraits(.isHeader)
    }

    /// The scene behind the curtain does not light the buttons above it.
    private var ink: SIMD3<Int32> { m.ready ? headerInk : .zero }

    private func controlGlass(_ index: Int) -> Glass {
        let sample = ink[index]
        if reduceTransparency || contrast == .increased {
            return .regular.tint((sample == 1 ? Color.white : .black).opacity(0.74)).interactive(!reduceMotion)
        }
        return CompanionGlass.surface(bright: sample == 1, interactive: !reduceMotion, mixed: sample == 2)
    }

    private var back: some View {
        Button(action: close) {
            CompanionGlyph(.back).frame(width: 23, height: 23)
                .frame(width: 46, height: 46).contentShape(.circle)
        }
        .buttonStyle(CompanionPressStyle())
        .foregroundStyle(.white)
        .glassEffect(.regular.tint(.black.opacity(0.25)).interactive(!reduceMotion), in: .circle)
        .accessibilityLabel(copy(m.choosingCharacter ? "companion.close" : "companion.back"))
        .accessibilityIdentifier("companion.back")
        .allowsHitTesting(popover == nil)
    }

    @ViewBuilder private var lead: some View {
        if m.choosingCharacter {
            if onClose != nil { back }
        } else {
            Button {
                #if COMPANION_STANDALONE
                chooseCharacter()
                #else
                editing = false; expanded = false; attachmentMenu = false
                feedback(.lens)
                m.pauseListening()
                CompanionDiaryWriter.shared.settle(m.character)
                withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.5, bounce: 0.04)) {
                    visit += 1
                    showingOverview = true
                }
                #endif
            } label: {
                CompanionAvatar(look: m.character, active: true, feed: m.portrait)
                    .frame(width: 40, height: 40).clipShape(.circle)
                    .frame(width: 46, height: 46).contentShape(.circle)
            }
            .buttonStyle(CompanionPressStyle())
            .glassEffect(controlGlass(0), in: .circle)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { graphics.glassRegions[1] = $0 }
            .allowsHitTesting(popover == nil)
            #if COMPANION_STANDALONE
            .accessibilityLabel(copy("companion.characters")).accessibilityIdentifier("companion.characters")
            #else
            .accessibilityLabel(m.character.name + ", " + copy("companion.overview.title"))
            .accessibilityIdentifier("companion.overview.open")
            #endif
        }
    }

    private var header: some View {
        HStack {
            lead
            // Settings stays in this corner whatever the other side holds.
            Spacer()
            settings
        }
        .overlay {
            if showPerformance {
                CompanionPerformanceMeter(graphics: graphics).padding(.horizontal, 80)
            } else if !m.choosingCharacter {
                name().padding(.horizontal, 78)
            }
        }
    }

    private var settings: some View {
        let index = 1
        return Button {
            if popover != nil { dismissMenu(); return }
            editing = false
            expanded = false
            attachmentMenu = false
            wake()
            feedback(.lens)
            withAnimation(menuMotion) { popover = .menu }
        } label: {
            CompanionGlyph(.settings, active: popover != nil)
                .frame(width: 24, height: 24)
                .frame(width: 46, height: 46).contentShape(.circle)
        }
        .buttonStyle(CompanionPressStyle())
        .foregroundStyle(ink[index] == 1 ? Color.black : .white)
        .glassEffect(controlGlass(index), in: .circle)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { graphics.glassRegions[index+1] = $0 }
        #if !COMPANION_STANDALONE
        .overlay(alignment: .topTrailing) {
            if messages.unread(m.character) > 0 {
                Circle().fill(.red).frame(width: 11, height: 11).allowsHitTesting(false)
            }
        }
        #endif
        .accessibilityLabel(copy(popover == nil ? "companion.options" : "companion.graphics.done"))
        .accessibilityIdentifier("companion.settings")
    }

    private func dismissMenu() {
        unsaved = false
        withAnimation(menuMotion) { popover = nil }
        feedback(.lens)
        wake()
    }

    private func confirm() {
        m.confirmChoice()
        let shot = selectedShot ?? .home
        m.lens.compose(shot)
        selectedShot = shot
        feedback(.reset)
    }

    private var arrow: some View {
        Image(icon: "arrow.forward")
            .font(.face(size: 21, weight: .semibold))
            .frame(width: rail == nil ? 46 : 52, height: rail == nil ? 46 : 52)
            .glassEffect(.regular.interactive(!reduceMotion), in: .circle)
            .accessibilityHidden(true)
    }

    private func dock(_ layout: CompanionStageLayout, compact: Bool) -> some View {
        let margin: CGFloat = layout.split ? min(28, layout.readingWidth * 0.055) : m.choosingCharacter ? 20 : layout.gutter
        return Group {
            if m.choosingCharacter {
                ViewThatFits(in: .vertical) {
                    chooser(compact: compact).fixedSize(horizontal: false, vertical: true)
                    ScrollView { chooser(compact: true) }.scrollIndicators(.hidden)
                }
            } else {
                conversation(compact: compact, split: layout.split)
            }
        }
        .padding(.horizontal, margin)
        .frame(maxWidth: layout.split ? layout.readingWidth : m.choosingCharacter ? 570 : 646)
    }

    private func chooser(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 12) {
            Group {
                Text(copy("companion.chooseTitle"))
                    .font(.face(.subheadline,.semibold)).foregroundStyle(.white.opacity(0.78))
                    .accessibilityAddTraits(.isHeader)
                Button(action: confirm) {
                    HStack(spacing: 12) {
                        Text(m.character.name)
                            .font(.companionSerif(compact ? 40 : 50, .largeTitle))
                            .tracking(-0.8).lineLimit(1).minimumScaleFactor(0.55)
                            .id(m.character.identity).transition(reduceMotion ? .opacity : .init(.blurReplace))
                        Spacer(minLength: 0)
                        if m.ready { arrow }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(CompanionPressStyle())
                .disabled(!m.ready)
                .accessibilityLabel(m.character.pick)
                .accessibilityIdentifier("companion.pick." + m.character.id)
                Text(m.character.intro)
                    .font(.body).foregroundStyle(.white.opacity(0.84)).fixedSize(horizontal: false, vertical: true)
                    .id(m.character.identity).transition(reduceMotion ? .opacity : .init(.blurReplace))
            }
            .opacity(popover == .appearance ? 0 : 1)
            .accessibilityHidden(popover == .appearance)
            roster(compact: compact)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pickerHeight = $0 }
                .padding(.top, compact ? 0 : 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 3)
    }

    private func roster(compact: Bool) -> some View {
        CompanionSwitcher(m: m, compact: compact, styling: popover == .appearance, touched: { feedback(.lens) },
                          choose: { item in withAnimation(motion) { m.select(m.preferredLook(for: item)) } },
                          dress: { withAnimation(motion) { popover = .appearance } })
            .frame(maxWidth: .infinity)
    }

    private var framing: some View {
        // Separate glass surfaces keep the button's hit region stable as
        // the menu opens. The two surfaces must never merge into a single lens.
        VStack(alignment: .trailing, spacing: 14) {
            framingButton
            if expanded {
                framingChoices.frame(width: 202)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.94, anchor: .topTrailing).combined(with: .opacity))
            }
        }
        .opacity(dimmed && !voiceOver ? 0.84 : 1)
    }

    private var framingButton: some View {
        Button {
            attachmentMenu = false; expanded.toggle(); feedback(.lens); wake()
        } label: {
            CompanionGlyph(.expand, active: expanded)
                .frame(width: 23, height: 23).frame(width: 46, height: 46).contentShape(.circle)
        }
        .buttonStyle(CompanionPressStyle())
        .foregroundStyle(ink.z == 1 ? Color.black : .white)
        .glassEffect(controlGlass(2), in: .circle)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { graphics.glassRegions[3] = $0 }
        .accessibilityLabel(copy("companion.framing"))
        .accessibilityIdentifier("companion.framing")
    }

    private var framingChoices: some View {
        VStack(alignment: .trailing, spacing: 0) {
            ForEach(CompanionLens.Shot.allCases, id: \.self) { shot in
                let label = copy("companion.shot." + shot.rawValue)
                Button {
                    selectedShot = shot
                    expanded = false
                    wake()
                    m.lens.compose(shot)
                    feedback(.reset)
                } label: {
                    HStack(spacing: 8) {
                        Text(label).lineLimit(1).minimumScaleFactor(0.72)
                        CompanionGlyph(.check)
                            .frame(width: 19, height: 19)
                            .opacity(selectedShot == shot ? 1 : 0)
                    }
                    .font(.face(.subheadline,.medium))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .trailing).padding(.horizontal, 14).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("companion.shot." + shot.rawValue)
                .accessibilityAddTraits(selectedShot == shot ? .isSelected : [])
            }
        }
        .padding(.vertical, 3).dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .glassEffect(CompanionGlass.menu, in: .rect(cornerRadius: 23))
    }

    private func conversation(compact: Bool, split: Bool) -> some View {
        VStack(spacing: 10) {
            if split && !editing && !showPerformance && !attachmentMenu {
                name(wide: true).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 8)
            }
            Group {
            if !editing && (m.captions || !m.note.isEmpty), let phrase = m.subtitle {
                CompanionSubtitle(phrase: phrase, compact: compact)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { graphics.captionFrame = $0 }
                    .onDisappear { graphics.captionFrame = .zero }
                    .transition(.opacity)
            }
            if !m.note.isEmpty && m.ready {
                Text(m.note).font(.face(.footnote,.medium)).lineLimit(3).multilineTextAlignment(.center)
                    .shadow(color: .black, radius: 5)
            } else if m.phase != .idle && (m.phase != .speaking || !m.captions) {
                Text(status).font(.face(.subheadline,.semibold)).shadow(color: .black, radius: 4, y: 1)
                    .accessibilityIdentifier("companion.stage.status")
            }
            }
            CompanionComposer(m: m, graphics: graphics, editing: $editing,
                              showingAttachments: $attachmentMenu, photoItem: $photoItem,
                              cameraActive: cameraOpen || requestingCamera,
                              captureTransition: captureTransition, menuFrame: attachmentFrame, openCamera: camera,
                              openPhotos: photos, interact: { expanded = false; wake() })
        }.frame(maxWidth: .infinity)
            .animation(.easeInOut(duration: reduceMotion ? 0.1 : 0.19), value: m.subtitle)
    }

    private func chooseCharacter() {
        editing = false; expanded = false; m.interrupt()
        feedback(.lens)
        m.choosingCharacter = true; wake()
    }
    private func wake() { interaction &+= 1; dimmed = false }
    private func close() {
        editing = false
        attachmentMenu = false
        popover = nil
        #if COMPANION_STANDALONE
        m.interrupt()
        #else
        // She stays, with the conversation still going, unless there is no
        // small window to go to.
        if screen == nil { m.interrupt() }
        CompanionDiaryWriter.shared.settle(m.character)
        #endif
        onClose?()
    }
    #if !COMPANION_STANDALONE
    private func connectMedia() {
        m.photoGuide.host = media.host
        m.photoGuide.switchMode = { [weak m] online in
            guard let m, m.online != online else { return }
            m.switchRoute()
        }
        media.availableSlots = 1
        media.receive = { [weak m] file in
            guard let m, !m.choosingCharacter, !m.active else { return }
            if file.mime == "text/plain", let text = String(data: file.bytes, encoding: .utf8) {
                m.prompt += (m.prompt.isEmpty ? "" : "\n") + text
                return
            }
            let revision = m.revision
            Task { [weak m] in
                let jpeg = await Task.detached(priority: .userInitiated) { CompanionCamera.thumbnail(file.bytes) }.value
                guard let m, m.revision == revision, !m.choosingCharacter, !m.active else { return }
                guard let jpeg else { m.note = companionText("companion.photoError"); return }
                m.photo = jpeg
                m.note = ""
                m.checkPhoto()
            }
        }
    }
    #endif

    #if !COMPANION_STANDALONE
    private var liveMotion: Animation { reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.52, bounce: 0.12) }

    private func startLive() {
        guard m.ready, !m.choosingCharacter, !paged else { return }
        guard m.offersLocal || m.offersOnline else { m.note = copy("voice.voice_conversation.choose_an_installed_model_in"); return }
        m.interrupt()
        editing = false
        expanded = false
        live.companion = m
        withAnimation(liveMotion) { attachmentMenu = false; live.open() }
    }

    private func endLive() {
        withAnimation(liveMotion) { live.close() }
        m.note = ""
        wake()
    }
    #endif

    private func attach(_ jpeg: Data?) {
        guard let jpeg else { m.note = copy("companion.photoError"); return }
        m.photo = jpeg; m.note = ""; wake()
    }

    private func photos() {
        #if !COMPANION_STANDALONE
        presentMedia(.photos)
        #endif
    }

    #if !COMPANION_STANDALONE
    private func presentMedia(_ mode: MediaPanel.Mode) {
        guard let host = media.host, host.presentedViewController == nil, attachmentMenu,
              !m.choosingCharacter, !m.active else { return }
        editing = false
        let revision = m.revision
        let visible = $attachmentMenu
        let frame = attachmentFrame
        let source = MediaPanel.Origin(frame: { frame.value }, radius: 26) { [weak m] covered in
            // The glass closes once the panel stands over it, and opens again
            // underneath while the panel folds back.
            guard let m, m.revision == revision, !m.choosingCharacter, !m.active else { return }
            visible.wrappedValue = !covered
        }
        media.presentPanel(mode, from: source, back: {}, closed: nil)
    }
    #endif

    private func camera() {
        #if !COMPANION_STANDALONE
        startLive()
        #else
        guard !requestingCamera, !cameraOpen else { return }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            attachmentMenu = false
            m.note = copy("companion.cameraUnavailable")
            return
        }
        requestingCamera = true
        Task {
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            requestingCamera = false
            guard scene != .background, !m.choosingCharacter, !m.active, !paged else { return }
            if allowed {
                // The permission sheet may finish before SwiftUI returns to .active.
                if scene == .inactive { awaitingCameraActivation = true }
                else { presentCamera() }
            } else {
                attachmentMenu = false
                m.note = copy("companion.cameraUnavailable")
            }
        }
        #endif
    }

    private func presentCamera() {
        awaitingCameraActivation = false
        guard !m.choosingCharacter, !m.active, !paged else { return }
        editing = false
        cameraOpen = true
    }

    private enum Cue { case lens, reset }
    private func feedback(_ cue: Cue) {
        #if !COMPANION_STANDALONE
        guard m.phase != .listening else { return }
        switch cue {
        case .lens: TouchFeedback.shared.play(.detent)
        case .reset:
            TouchFeedback.shared.playDynamicPattern(minimumInterval: 0.1) {
                let pulses = [(0.0, Float(0.35), Float(0.62)), (0.047, 0.16, 0.28)]
                return try CHHapticPattern(events: pulses.map { time, force, edge in
                    CHHapticEvent(eventType: .hapticTransient, parameters: [
                        .init(parameterID: .hapticIntensity, value: force),
                        .init(parameterID: .hapticSharpness, value: edge)
                    ], relativeTime: time)
                }, parameters: [])
            }
        }
        #endif
    }
}

#if COMPANION_STANDALONE
extension Font {
    static func face(_ style: TextStyle, design: Design? = nil, weight: Weight? = nil) -> Font { .system(style, design: design, weight: weight) }
    static func face(_ style: TextStyle, _ weight: Weight) -> Font { .system(style, weight: weight) }
    static func face(size: CGFloat, weight: Weight? = nil, design: Design? = nil) -> Font { .system(size: size, weight: weight, design: design) }
}
#endif

/// Where the controls stand when the display has a status side.
struct CompanionRail: Equatable { let centerX, top: CGFloat }

extension Font {
    static func companionSerif(_ size: CGFloat, _ style: UIFont.TextStyle) -> Font {
        #if COMPANION_STANDALONE
        .system(size: size, design: .serif)
        #else
        Font(TideTheme.serif(size, .regular, style))
        #endif
    }
}

enum CompanionGlass {
    static func surface(bright: Bool, interactive: Bool = true, mixed: Bool = false) -> Glass {
        Glass.clear.tint(.black.opacity(bright ? 0.045 : mixed ? 0.38 : 0.22)).interactive(interactive)
    }

    static var menu: Glass { .clear.tint(.black.opacity(0.52)) }
}

/// The material is local to the caption. Its feathered edges leave the
/// stage and input controls untouched as individual phrases dissolve.
struct CompanionSubtitle: View {
    let phrase: String
    let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var typeSize: CGFloat = 19

    private var dissolve: AnyTransition {
        .modifier(active: Defocus(radius: reduceMotion ? 0 : 2.2, opacity: 0),
                  identity: Defocus(radius: 0, opacity: 1))
    }

    private struct Defocus: ViewModifier {
        let radius: CGFloat
        let opacity: Double
        func body(content: Content) -> some View {
            content.blur(radius: radius).opacity(opacity)
        }
    }

    var body: some View {
        let size = min(typeSize, compact ? 21 : 25)
        ZStack(alignment: .bottom) {
            Text(verbatim: phrase)
                .font(.face(size: size, weight: .medium, design: .default))
                .tracking(0.17).lineSpacing(3)
                .multilineTextAlignment(.center)
                .lineLimit(3).minimumScaleFactor(0.75)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.65), radius: 1.5, y: 1)
                .shadow(color: .black.opacity(0.42), radius: 7, y: 2)
                .id(phrase).transition(dissolve)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 9)
        .frame(maxWidth: 480, minHeight: size * 2.8, alignment: .bottom)
        .allowsHitTesting(false)
        .accessibilityIdentifier("companion.reply")
    }
}

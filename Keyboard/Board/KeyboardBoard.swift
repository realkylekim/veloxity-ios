import CoreHaptics
import UIKit

/// What the keyboard needs from the place it is shown in: the system extension, or the test page in the app.
@MainActor protocol KeyboardHost:AnyObject {
    var target:any TextTarget { get }
    /// Full Access. The app itself always has it.
    var access:Bool { get }
    var needsGlobe:Bool { get }
    var keyboard:UIKeyboardType { get }
    var enter:UIReturnKeyType { get }
    func nextKeyboard(from view:UIView,with event:UIEvent?)
    func hideKeyboard()
    func resized()
    /// The language changed, so the system can show its name.
    func spoke(_ language:String)
}

/// The whole keyboard: one adaptive row on top, keys below, and a surface that grows from the needle over both.
final class KeyboardBoard:UIView,KeyPadDelegate,CandidateBarDelegate {
    weak var host:(any KeyboardHost)? { didSet { session.target = host?.target } }
    let session:InputSession
    let desk:WritingDesk
    private(set) var settings:KeyboardSettings
    let habits:Habits
    let bar = CandidateBar()
    let pad = KeyPad()
    let surface = Surface()
    let answer = AnswerPage()
    let field = LineField()
    let grid = CandidateGrid()
    var emoji:EmojiPage?
    var clips:ClipPage?
    let handButton:UIButton
    let modeList = UIStackView()
    let hint = WritingHint()
    var suggested:WritingHint.Hint?
    var page = KeyPage.letters
    var shift = ShiftState.off
    var manualShift = false
    var metrics = KeyMetrics()

    /// Closed, open to write in, or open with an answer over the keys.
    enum Talk { case closed, line, answer }
    var talk = Talk.closed
    /// The line looks for emoji instead of asking.
    var searching = false
    /// The line takes words to search GIPHY for.
    var seeking = false
    /// A finger holds the surface: how far the line is open, or how far the answer has been pulled down.
    var held:CGFloat?, pulledDown:CGFloat = 0
    var asking:Bool { talk != .closed && !searching }
    var turns:[WritingTask.Turn] = []
    /// What the person brought in: words, or a picture for the app to read.
    var shared = "", sharedPicture = false, reading = false
    var lastKana:(key:Key,at:TimeInterval,step:Int)?
    let tap = UIImpactFeedbackGenerator(style:.light), thud = UIImpactFeedbackGenerator(style:.rigid), soft = UIImpactFeedbackGenerator(style:.soft), tick = UISelectionFeedbackGenerator(), notice = UINotificationFeedbackGenerator()
    /// What the writing tools put into the document, so one tap can take it back.
    struct Applied { let added:String, original:String }
    var applied:Applied?
    /// The words a task works on, and how they were found.
    struct Source { var text = "", chosen = false, after = "" }
    var source = Source()
    var dotID = ""
    /// The draft a next request is about, and the words chosen in it.
    var draft = "", part = ""
    /// Ask as soon as what was copied has been read.
    var asksAtOnce = false

    init(settings:KeyboardSettings,habits:Habits,desk:WritingDesk? = nil) {
        let desk = desk ?? WritingDesk()
        self.settings = settings
        self.habits = habits
        self.desk = desk
        let last = KeyboardCatalog.mode(UserDefaults.standard.string(forKey:"keyboard.last") ?? "")
        let mode = last.flatMap { settings.active.contains($0) ? $0 : nil } ?? settings.active.first ?? KeyboardCatalog.suggested()[0]
        session = InputSession(mode:mode,settings:settings,habits:habits)
        weak var me:KeyboardBoard?
        handButton = .worded("",name:"Use both hands",id:"hand.both") { me?.use(.both) }
        super.init(frame:.zero)
        me = self
        pad.delegate = self
        bar.delegate = self
        grid.isHidden = true
        // Letters above the fingers rise over the row on top.
        pad.layer.zPosition = 1
        answer.alpha = 0
        answer.isHidden = true
        for view in [surface,pad,grid,answer,bar,handButton] as [UIView] { addSubview(view) }
        modeList.axis = .vertical
        modeList.isHidden = true
        modeList.backgroundColor = KeyInk.balloon
        modeList.layer.cornerRadius = 14
        modeList.layer.cornerCurve = .continuous
        modeList.layer.zPosition = 3
        modeList.layer.shadowOpacity = 0.18
        modeList.layer.shadowRadius = 14
        modeList.isLayoutMarginsRelativeArrangement = true
        modeList.layoutMargins = UIEdgeInsets(top:6,left:0,bottom:6,right:0)
        addSubview(modeList)
        session.onCandidates = { [weak self] in self?.refreshBar() }
        session.onMode = { [weak self] in self?.modeChanged() }
        desk.onPhase = { [weak self] in self?.showDesk() }
        hint.onHint = { [weak self] found in self?.suggested = found; self?.refreshBar() }
        grid.onPick = { [weak self] item in self?.picked(item) }
        wireAnswer()
        applyLook()
    }
    required init?(coder:NSCoder) { fatalError() }

    // MARK: Life

    /// Called whenever the keyboard comes on screen or moves to another field.
    func appear() {
        session.target = host?.target
        shift = .off; manualShift = false
        page = numeric ? .numbers : .letters
        tick.prepare()
        session.follow()
        rebuild()
        session.refresh()
        pickUp()
    }
    func disappear() {
        session.finish()
        hint.forget()
        desk.cancel()
        pad.reset()
        close(animated:false)
        habits.write()
    }
    func update(_ next:KeyboardSettings) {
        guard next != settings else { return }
        settings = next
        session.settings = next
        if !next.active.contains(session.mode), let first = next.active.first { session.change(to:first) }
        applyLook()
        rebuild()
    }
    func applyLook() { overrideUserInterfaceStyle = settings.look == .light ? .light : settings.look == .dark ? .dark : .unspecified }
    /// The text or the cursor moved without the keyboard.
    func moved() {
        guard talk == .closed else { return }
        updateShift()
        refreshBar()
        session.refresh()
    }
    var numeric:Bool { [.numberPad,.decimalPad,.phonePad,.asciiCapableNumberPad].contains(host?.keyboard ?? .default) }
    var sensitive:Bool { host?.target.sensitive ?? false }

    // MARK: Layout

    func measure(_ width:CGFloat,landscape:Bool,pad isPad:Bool) -> CGFloat {
        var next = KeyMetrics(width:width,pad:isPad && width > 560,landscape:landscape)
        let engine = session.mode.input.engine
        let rows = engine == .kana ? 4 : (session.mode.input.rows?.count ?? 3) + 1
        next.rows = page == .numbers ? 4 : rows + (settings.numberRow && engine != .kana ? 1 : 0)
        if metrics != next { metrics = next; pad.metrics = metrics; setNeedsLayout() }
        return next.height
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        bar.frame = CGRect(x:0,y:0,width:bounds.width,height:metrics.bar)
        let keys = CGRect(x:0,y:metrics.bar,width:bounds.width,height:max(0,bounds.height - metrics.bar))
        // The keys may be on their way somewhere, so their place is set apart from their movement.
        pad.bounds = CGRect(origin:.zero,size:keys.size)
        pad.center = CGPoint(x:keys.midX,y:keys.midY)
        let hand = metrics.landscape || metrics.pad ? .both : settings.hand
        let room = min(72,bounds.width * 0.17)
        pad.inset = hand == .left ? (0,room) : hand == .right ? (room,0) : (0,0)
        handButton.isHidden = hand == .both || page == .emoji || page == .clips || talk == .answer
        handButton.frame = CGRect(x:hand == .left ? bounds.width - room : 0,y:keys.midY - 40,width:room,height:80)
        grid.bounds = pad.bounds; grid.center = pad.center
        // The emoji take the row on top as well.
        emoji?.bounds = CGRect(origin:.zero,size:bounds.size); emoji?.center = CGPoint(x:bounds.midX,y:bounds.midY)
        clips?.bounds = pad.bounds; clips?.center = pad.center
        answer.bounds = CGRect(x:0,y:0,width:max(0,bounds.width - 8),height:max(0,keys.height - 4))
        answer.center = CGPoint(x:bounds.midX,y:keys.minY + answer.bounds.height / 2)
        shapeSurface()
        let list = modeList.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let high = min(list.height,listsTop ? keys.height - 8 : keys.maxY - metrics.pitch - 8), wide = max(200,list.width)
        modeList.bounds.size = CGSize(width:wide,height:high)
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        modeList.center = CGPoint(x:rtl ? bounds.width - 8 - wide / 2 : 8 + wide / 2,y:(listsTop ? keys.minY + 4 : max(4,keys.maxY - metrics.pitch - high - 4)) + high / 2)
        modeList.layer.shadowPath = UIBezierPath(roundedRect:modeList.bounds,cornerRadius:14).cgPath
    }
    func shapeSurface() {
        let disc = bar.disc, whole = bar.whole
        switch talk {
        case .answer:
            surface.alpha = 1
            let high = max(whole.height,bounds.height - whole.minY - 3 - pulledDown)
            // The corner of the open surface follows the keys: their radius and the distance around them.
            surface.shape(CGRect(x:whole.minX,y:whole.minY,width:whole.width,height:high),min(whole.height / 2,metrics.radius + 8.5))
        default:
            let t = held ?? (talk == .closed ? 0 : 1)
            let width = disc.width + (whole.width - disc.width) * t
            let x = disc.minX > whole.midX ? disc.maxX - width : disc.minX
            surface.shape(CGRect(x:x,y:whole.minY,width:width,height:whole.height),whole.height / 2)
            // At rest there is only the word.
            surface.alpha = min(1,t * 5)
        }
    }
    func rebuild() {
        updateShift(rebuild:false)
        let modes = settings.active
        pad.show(KeyPlan.Context(mode:session.mode,page:page == .emoji || page == .clips ? .letters : page,shift:shift,keyboard:host?.keyboard ?? .default,
                                 enter:talk == .closed ? host?.enter ?? .default : searching ? .done : seeking ? .search : .send,numberRow:settings.numberRow && session.mode.input.engine != .kana,
                                 globe:host?.needsGlobe ?? false,languages:modes.count,pad:metrics.pad))
        pad.isHidden = page == .emoji || page == .clips
        emoji?.isHidden = page != .emoji
        clips?.isHidden = page != .clips
        bar.isUserInteractionEnabled = page != .emoji
        bar.alpha = page == .emoji ? 0 : 1
        bar.undoes = applied != nil
        let asks = settings.features.contains(.ask)
        bar.name(asks && !sensitive ? dot?.name ?? "Dot" : "",invite:!asks ? "" : sensitive ? KeyWords.say("Off in private fields") : KeyWords.say("Ask %@",dot?.name ?? "Dot"))
        bar.canBring = !searching && !seeking && !reading
        bar.sendWord = seeking ? "Search" : "Ask"
        refreshBar()
        setNeedsLayout()
        host?.resized()
    }
    func modeChanged() {
        UserDefaults.standard.set(session.mode.id,forKey:"keyboard.last")
        host?.spoke(session.mode.region)
        shift = .off
        rebuild()
        UIAccessibility.post(notification:.announcement,argument:session.mode.name)
    }
    func updateShift(rebuild again:Bool = true) {
        guard shift != .locked, !manualShift else { return }
        let next:ShiftState = page == .letters && session.capital ? .once : .off
        if next != shift { shift = next; if again { rebuild() } }
    }
    func refreshBar() {
        updateShift()
        placeLine()
        let writing = session.composition?.isEmpty == false
        if searching {
            let words = field.text
            bar.tools = []
            bar.show(words.isEmpty ? [] : EmojiIndex.shared.search(words).prefix(24).map { Candidate(text:$0,consumed:0,cost:0,kind:.emoji) },dense:true,hint:nil)
            placeLine()
            return
        }
        var words:String?
        if !writing, talk == .closed { switch suggested { case .next(let text): words = text; case .fix(_,let better): words = better; case nil: break } }
        bar.showsMore = session.candidates.count > 6
        // While someone writes to the assistant, only the syllable being made needs words.
        let offered = writing || applied != nil ? [] : quickTools()
        bar.tools = offered
        if asking, !writing { bar.show([],dense:session.mode.isDense,hint:nil); return }
        // Undo stays in reach until the next key.
        // Words that are chosen call for tools, not for the next word.
        let chosen = !writing && !offered.isEmpty && host?.target.selected.isEmpty == false
        bar.show(chosen || applied != nil && !writing ? [] : session.candidates,dense:session.mode.isDense,hint:applied == nil && !chosen ? words : nil)
        if !grid.isHidden { if session.candidates.isEmpty { expand(false) } else { grid.show(session.candidates) } }
    }

    // MARK: Keys

    var glides:Bool { settings.glide && session.mode.input.engine == .alphabet && session.mode.lexiconName != nil && page == .letters }
    var previews:Bool { settings.characterPreview }
    func feedback(_ kind:KeyPad.Feedback) {
        if settings.sound { UIDevice.current.playInputClick() }
        // iOS gives a keyboard no haptics without Full Access.
        guard settings.haptics, host?.access == true else { return }
        let strength = settings.hapticStrength
        switch kind {
        case .letter: tap.impactOccurred(intensity:strength * 0.75)
        case .action: soft.impactOccurred(intensity:strength)
        case .remove: thud.impactOccurred(intensity:strength * 0.55)
        case .select: tick.selectionChanged()
        case .open: soft.impactOccurred(intensity:min(1,strength * 1.3))
        case .placed: notice.notificationOccurred(.success)
        }
    }
    var languages:Bool { settings.active.count > 1 }
    func pulled(_ distance:CGFloat,speed:CGFloat,done:Bool) {
        guard done else {
            // The keys come along a little, and more slowly the further they are pulled.
            let pull = distance / (1 + abs(distance) / 160) * 0.5
            pad.transform = KeyMotion.still ? .identity : CGAffineTransform(translationX:pull,y:0)
            pad.alpha = 1 - min(0.45,abs(distance) / 260)
            return
        }
        if abs(distance) > 42 || abs(speed) > 420, distance != 0 { change(distance < 0 ? 1 : -1) }
        else { KeyMotion.spring(0.36,0.2) { self.pad.transform = .identity; self.pad.alpha = 1 } }
    }
    func variants(_ key:Key) -> [String] {
        if let digits = extraDigits(key) { return digits }
        let layout = session.mode.layout
        if [.cangjie,.quick].contains(session.mode.input.engine) { return [key.text.uppercased()] }
        let base = key.text.lowercased()
        let found = layout.variants[base]?.all ?? layout.variants[key.text]?.all ?? []
        let locale = Locale(identifier:session.mode.region)
        return key.text != base ? found.map { $0.uppercased(with:locale) } : found
    }
    func extraDigits(_ key:Key) -> [String]? {
        let marks:[String:[String]] = ["$":["€","£","¥","₩","₹"],"-":["–","—","•"],"/":["\\"],"&":["§"],"\"":["“","”","„","«","»"],"'":["’","‘","`"],"?":["¿"],"!":["¡"],".":["…"],"%":["‰"],"=":["≠","≈"],"0":["°"],
            "。":["．","…"],"，":["、","；"],"「":["『","《","〈"],"」":["』","》","〉"],"？":["?"],"！":["!"]]
        return page == .letters && key.text.first?.isLetter == true ? nil : marks[key.text]
    }
    func typed(_ text:String,flicked:Bool) {
        settle()
        // The same kana key again soon steps to its next letter, for people who tap instead of flick.
        if session.mode.input.engine == .kana, page == .letters {
            let now = CACurrentMediaTime()
            let group = session.mode.input.flick?.joined().first { $0.hasPrefix(text) }.map { $0.map(String.init) } ?? []
            if !flicked, group.count > 1, let last = lastKana, last.key.text == text, now - last.at < 0.75, session.composition?.isEmpty == false || "、。？！…".contains(text) {
                let step = (last.step + 1) % group.count
                session.delete()
                session.type(group[step])
                lastKana = (last.key,now,step)
                return
            }
            lastKana = flicked ? nil : (Key(text:text),now,0)
        }
        session.type(text)
        if shift == .once { shift = .off; manualShift = false; rebuild() }
        // One symbol after a space usually means going back to writing.
        if page == .symbols, text == "'" { page = .letters; rebuild() }
        watch()
    }
    func pressed(_ role:Key.Role,_ key:Key,_ view:UIView,_ event:UIEvent?) {
        switch role {
        case .shift:
            manualShift = true
            shift = shift == .off ? .once : .off
            rebuild()
        case .space:
            settle()
            session.space()
            if page == .symbols || page == .more { page = .letters; rebuild() }
            manualShift = false
            watch()
        case .enter:
            settle()
            if talk != .closed, session.composition?.isEmpty != false { submit(); return }
            session.enter()
            manualShift = false
        case .modify: session.type("゛゜小")
        case .page(.emoji): showEmoji()
        case .page(.clips): showClips()
        case .page(let next):
            let forward = page == .letters || next == .more
            expand(false)
            pad.slide(CGPoint(x:forward ? 26 : -26,y:0)) { page = next; rebuild() }
        case .globe: host?.nextKeyboard(from:view,with:event)
        case .language: nextLanguage()
        case .hand: key.role == .language ? showModes() : showMore()
        case .dismiss: host?.hideKeyboard()
        case .type, .delete: break
        }
    }
    func shiftLocked() { shift = shift == .locked ? .off : .locked; manualShift = shift == .locked; rebuild() }
    func deleting(_ step:Int) {
        settle()
        if step > 18 { session.deleteWord() } else { session.delete() }
        manualShift = false
        if step == 0 { watch() }
    }
    func cursor(_ offset:Int) { session.finish(); session.target?.move(session.mode.isRightToLeft ? -offset : offset) }
    func glided(_ path:[CGPoint]) {
        settle()
        session.glide(path) { [weak self] done in
            guard let self, done else { return }
            if shift == .once { shift = .off; manualShift = false; rebuild() }
            watch()
        }
    }
    /// Any key ends the chance to undo and closes the small list.
    func settle() {
        modeList.isHidden = true
        guard applied != nil else { return }
        applied = nil
        rebuild()
    }
    func nextLanguage() { change(1) }
    func change(_ step:Int) {
        let modes = settings.active
        guard modes.count > 1, let at = modes.firstIndex(of:session.mode) else { return }
        feedback(.select)
        pad.slide(CGPoint(x:CGFloat(step) * 44,y:0)) { session.change(to:modes[(at + step + modes.count) % modes.count]) }
    }
    /// Everything that is not typing, in words.
    func showMore() {
        var rows:[(String,String,Bool,()->Void)] = [(KeyWords.say("Emoji"),"more.emoji",false,{ [weak self] in self?.showEmoji() }),
                                                    (KeyWords.say("Clipboard and phrases"),"more.clips",false,{ [weak self] in self?.showClips() })]
        if settings.features.contains(.voice), host?.access == true { rows.append((KeyWords.say("Dictate in Veloxity"),"more.voice",false,{ [weak self] in self?.dictate() })) }
        if !metrics.pad, !metrics.landscape {
            if settings.hand == .both { rows.append((KeyWords.say("One-handed keyboard"),"more.hand",false,{ [weak self] in self?.use(.right) })) }
            else {
                rows.append((KeyWords.say("Other side"),"more.side",false,{ [weak self] in guard let self else { return }; use(settings.hand == .right ? .left : .right) }))
                rows.append((KeyWords.say("Use both hands"),"more.both",false,{ [weak self] in self?.use(.both) }))
            }
        }
        if languages { rows.append((KeyWords.say("Languages"),"more.languages",false,{ [weak self] in self?.showModes() })) }
        list(rows,top:false)
    }
    func showModes() {
        list(settings.active.map { mode in (mode.name + (KeyboardCatalog.layout(mode.language).methods.count > 1 ? "  " + mode.short : ""),"mode." + mode.id,mode == session.mode,{ [weak self] in self?.session.change(to:mode) }) },top:false)
    }
    var listsTop = false
    /// A short list that grows from the key or the needle that was held.
    func list(_ rows:[(String,String,Bool,()->Void)],top:Bool) {
        modeList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        listsTop = top
        for (name,id,on,act) in rows {
            let button = UIButton(type:.system)
            var look = UIButton.Configuration.plain()
            look.title = name
            look.baseForegroundColor = on || !rows.contains { $0.2 } ? KeyInk.text : KeyInk.quiet
            look.titleTextAttributesTransformer = .init { var next = $0; next.font = .systemFont(ofSize:17,weight:on ? .semibold : .regular); return next }
            look.contentInsets = NSDirectionalEdgeInsets(top:9,leading:16,bottom:9,trailing:16)
            button.configuration = look
            button.contentHorizontalAlignment = .leading
            button.accessibilityIdentifier = id
            if on { button.accessibilityTraits.insert(.selected) }
            button.addAction(UIAction { [weak self] _ in self?.modeList.isHidden = true; act() },for:.touchUpInside)
            modeList.addArrangedSubview(button)
        }
        modeList.isHidden = false
        setNeedsLayout()
        layoutIfNeeded()
        modeList.alpha = 0
        if !KeyMotion.still { modeList.transform = CGAffineTransform(translationX:-modeList.bounds.width * 0.08,y:(top ? -1 : 1) * modeList.bounds.height * 0.1).scaledBy(x:0.84,y:0.8) }
        KeyMotion.spring(0.32,0.2) { self.modeList.transform = .identity }
        KeyMotion.fade(0.12) { self.modeList.alpha = 1 }
    }
    func use(_ hand:KeyboardSettings.Hand) {
        settings.hand = hand
        // Only the app writes the shared settings. This choice stays with the keyboard.
        UserDefaults.standard.set(hand.rawValue,forKey:"keyboard.hand")
        UIView.animate(springDuration:0.38,bounce:0.12) { self.setNeedsLayout(); self.layoutIfNeeded(); self.pad.layoutIfNeeded() }
    }

    // MARK: Pages

    func showEmoji() {
        session.finish()
        if emoji == nil {
            let view = EmojiPage()
            view.onPick = { [weak self] text in guard let self else { return }; session.pick(Candidate(text:text,consumed:0,cost:0,kind:.emoji)); feedback(.letter) }
            view.onLetters = { [weak self] in self?.backToLetters() }
            view.onDelete = { [weak self] step in self?.session.delete(); if step == 0 { self?.feedback(.action) } }
            view.onSearch = { [weak self] in self?.searchEmoji() }
            view.onGif = { [weak self] name in self?.copy(gif:name) }
            view.onCopy = { [weak self] data in self?.copy(picture:data) }
            view.onSeek = { [weak self] in self?.seekGif() }
            insertSubview(view,belowSubview:bar)
            emoji = view
        }
        emoji?.fill(settings.incognito ? [:] : habits.snapshot.emoji,access:host?.access == true,library:library,language:session.mode.language)
        turn(.emoji)
    }
    var library:GifPage.Library { !settings.giphy ? .off : host?.access != true ? .closed : Giphy.key == nil ? .keyless : .ready }
    /// The words are sent only when Search is tapped, never while they are being written.
    func seekGif() {
        guard library == .ready else { return }
        seeking = true
        turn(.letters)
        open()
    }
    func seek(_ words:String) {
        close()
        showEmoji()
        emoji?.find(words)
    }
    func copy(picture data:Data) {
        guard host?.access == true else { return }
        UIPasteboard.general.setData(data,forPasteboardType:"com.compuserve.gif")
        feedback(.placed)
    }
    func copy(gif name:String) {
        guard host?.access == true, let url = GifShelf.url(name), let data = try? Data(contentsOf:url) else { return }
        copy(picture:data)
        GifShelf.used(name)
    }
    func backToLetters() { turn(numeric ? .numbers : .letters); session.refresh() }
    /// Keys, emoji and phrases follow each other as if they lay below one another.
    func turn(_ next:KeyPage) {
        func view(_ page:KeyPage) -> UIView? { page == .emoji ? emoji : page == .clips ? clips : pad }
        let from = view(page), leaving = page
        page = next
        rebuild()
        guard let to = view(next), let from, from !== to, window != nil else { return }
        let up:CGFloat = next == .emoji || next == .clips ? 1 : -1
        from.isHidden = false
        to.alpha = 0
        if to === emoji || from === emoji { let shows = next != .emoji; bar.alpha = shows ? 0 : 1; KeyMotion.fade(0.18) { self.bar.alpha = shows ? 1 : 0 } }
        if !KeyMotion.still { to.transform = CGAffineTransform(translationX:0,y:30 * up) }
        KeyMotion.spring(0.36,0.12) { to.transform = .identity; if !KeyMotion.still { from.transform = CGAffineTransform(translationX:0,y:-22 * up) } }
        KeyMotion.fade(0.18) { to.alpha = 1; from.alpha = 0 } done:{ [weak self] _ in
            guard let self, page != leaving else { return }
            from.isHidden = true; from.alpha = 1; from.transform = .identity
        }
    }
    func searchEmoji() {
        searching = true
        turn(.letters)
        open()
    }
    var clipped:[String] = []
    func showClips() {
        session.finish()
        if clips == nil {
            let view = ClipPage()
            view.onPick = { [weak self] text in self?.session.finish(); self?.session.target?.insert(text); self?.feedback(.letter); self?.session.refresh() }
            view.onLetters = { [weak self] in self?.backToLetters() }
            view.onPaste = { [weak self] in
                guard let self, let text = UIPasteboard.general.string, !text.isEmpty else { return }
                session.target?.insert(text)
                keep(text)
                fillClips()
            }
            insertSubview(view,belowSubview:bar)
            clips = view
        }
        clipped = ClipStore.read(settings,access:host?.access == true) + clipped.filter { !ClipStore.read(settings,access:host?.access == true).contains($0) }
        fillClips()
        turn(.clips)
    }
    func fillClips() { clips?.fill(phrases:settings.phrases,clips:clipped,access:host?.access == true) }
    func keep(_ text:String) {
        guard !Sensitive.context(text), !settings.incognito else { return }
        clipped.removeAll { $0 == text }
        clipped.insert(text,at:0)
        clipped = Array(clipped.prefix(20))
        ClipStore.write(clipped,settings,access:host?.access == true)
    }
    func expand(_ open:Bool) {
        guard open != !grid.isHidden else { return }
        if open { grid.show(session.candidates); grid.isHidden = false; grid.alpha = 0; grid.transform = CGAffineTransform(translationX:0,y:-14) }
        bar.showsMore = true
        KeyMotion.spring(0.34,0.12) {
            self.grid.transform = open || KeyMotion.still ? .identity : CGAffineTransform(translationX:0,y:-14)
            if !KeyMotion.still { self.pad.transform = open ? CGAffineTransform(translationX:0,y:16) : .identity }
        }
        KeyMotion.fade(0.16) { self.grid.alpha = open ? 1 : 0; self.pad.alpha = open ? 0 : 1 } done:{ _ in if self.grid.alpha == 0 { self.grid.isHidden = true } }
    }

    // MARK: Suggestions

    func picked(_ item:Candidate) {
        feedback(.letter)
        if searching {
            close()
            session.pick(item)
            return
        }
        settle()
        session.pick(item)
        if session.composition?.isEmpty != false { expand(false) }
        watch()
    }
    func hinted() {
        guard let suggested else { return }
        feedback(.letter)
        self.suggested = nil
        switch suggested {
        case .next(let text):
            let before = session.target?.before ?? ""
            let glue = !session.mode.isDense && before.last.map { !$0.isWhitespace } == true && text.first?.isLetter == true && !before.isEmpty
            session.target?.insert((glue ? " " : "") + text)
            applied = Applied(added:(glue ? " " : "") + text,original:"")
            rebuild()
        case .fix(let original,let better):
            // The change is shown first. Replace is the person's own tap.
            source = Source(text:original,chosen:false,after:"")
            desk.arrive(WritingTask(kind:.proofread,text:original,language:session.mode.region),KeyboardAnswer(drafts:[better],replaces:true))
        }
    }
    func watch() {
        suggested = nil
        guard talk == .closed, !sensitive, session.composition?.isEmpty != false, let text = session.target?.before else { hint.stop(); return }
        hint.watch(text,settings,language:session.mode.region)
    }
    func tool(_ tool:CandidateBar.Tool) {
        feedback(.action)
        switch tool {
        case .expand: expand(grid.isHidden)
        case .undo: undo()
        }
    }
}

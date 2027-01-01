import UIKit

/// The keyboard's side of the assistant: the line, what is brought in, one-tap tools, and how an answer reaches the text.
extension KeyboardBoard {
    // MARK: The assistant

    var dot:KeyboardShare.Dot? { let all = KeyboardShare.dots; let id = dotID.isEmpty ? settings.dot : dotID; return all.first { $0.id == id } ?? all.first }
    var allowed:Bool { settings.features.contains(.ask) && !sensitive }

    func wireAnswer() {
        field.onChange = { [weak self] in self?.refreshBar() }
        answer.onUse = { [weak self] text,replace in self?.apply(text,replace:replace) }
        answer.onAgain = { [weak self] in guard let self, var next = desk.task else { return }; feedback(.action); next.attempt += 1; run(next) }
        answer.onAnswer = { [weak self] yes in self?.feedback(.select); self?.desk.answer(yes) }
        answer.onPart = { [weak self] in self?.placeLine() }
        answer.onLeave = { [weak self] in self?.leave() }
        answer.onPull = { [weak self] y,speed,done in self?.pull(y,speed,done) }
        bar.needle.addGestureRecognizer(UILongPressGestureRecognizer(target:self,action:#selector(holdNeedle)))
    }
    func type(into line:LineField?) {
        session.finish()
        session.target = line ?? host?.target
        shift = .off; manualShift = false
        rebuild()
        session.refresh()
    }
    func read() {
        guard let target = host?.target else { source = Source(); return }
        let chosen = target.selected
        source = chosen.isEmpty ? Source(text:target.before + target.after,chosen:false,after:target.after) : Source(text:chosen,chosen:true,after:"")
    }
    func needled() {
        guard talk == .closed else { feedback(.select); close(); return }
        guard allowed else { return }
        open()
    }
    func drawn(_ open:CGFloat,speed:CGFloat,done:Bool) {
        guard allowed || talk != .closed, talk != .answer else { if done { close() }; return }
        if done {
            held = nil
            if open > 0.5 { talk == .closed ? self.open(speed:speed) : settleLine(speed) } else { close(speed:speed) }
            return
        }
        if held == nil { feedback(.select); hint.stop() }
        held = open
        bar.openness = open
        shapeSurface()
        bar.layoutIfNeeded()
    }
    func settleLine(_ speed:CGFloat = 0) { move(0.4,0.16,speed) }
    /// Everything the surface touches moves on one spring, starting from where it is now.
    func move(_ duration:Double,_ bounce:Double,_ speed:CGFloat = 0,done:(()->Void)? = nil) {
        bar.setNeedsLayout()
        KeyMotion.spring(duration,bounce,speed:min(12,speed)) {
            self.bar.openness = self.talk == .closed ? 0 : 1
            self.bar.layoutIfNeeded()
            self.shapeSurface()
            self.surface.layoutIfNeeded()
        } done:{ _ in done?() }
    }
    func open(speed:CGFloat = 0) {
        guard talk == .closed else { return }
        feedback(.open)
        session.finish()
        hint.stop()
        suggested = nil
        expand(false)
        if !searching { if page != .letters { turn(numeric ? .numbers : .letters) }; if page == .numbers { page = .letters }; read() }
        talk = .line
        type(into:field)
        bar.typing = true
        placeLine()
        settleLine(speed)
        UIAccessibility.post(notification:.layoutChanged,argument:nil)
    }
    func close(speed:CGFloat = 0,animated:Bool = true) {
        let was = talk
        held = nil
        talk = .closed
        searching = false; seeking = false; reading = false
        turns = []; shared = ""; sharedPicture = false; draft = ""; part = ""
        ChatReader.drop(if:host?.access == true && desk.phase != .away)
        desk.cancel()
        bar.running = false; bar.typing = false
        surface.thinking = false
        modeList.isHidden = true
        field.set("")
        if was != .closed || session.target !== host?.target { type(into:nil) }
        guard animated else {
            pulledDown = 0
            bar.openness = 0
            answer.isHidden = true; answer.alpha = 0; answer.transform = .identity
            pad.alpha = 1; pad.transform = .identity
            setNeedsLayout()
            return
        }
        if was == .answer { showKeys() }
        move(was == .answer ? 0.42 : 0.36,0.1,speed) { }
        pulledDown = 0
    }
    /// The answer leaves and the keys come up from where they went.
    func showKeys() {
        KeyMotion.spring(0.4,0.12) { self.pad.transform = .identity; if !KeyMotion.still { self.answer.transform = CGAffineTransform(translationX:0,y:18) } }
        KeyMotion.fade(0.2) { self.pad.alpha = 1 }
        KeyMotion.fade(0.12) { self.answer.alpha = 0 } done:{ [weak self] _ in guard let self, talk != .answer else { return }; answer.isHidden = true; answer.transform = .identity }
    }
    func showAnswer() {
        guard talk != .answer else { return }
        let fromKeys = page == .letters || page == .symbols || page == .more || page == .numbers
        if !fromKeys { page = .letters }
        searching = false
        talk = .answer
        pulledDown = 0
        type(into:nil)
        bar.typing = false
        answer.isHidden = false
        answer.transform = KeyMotion.still ? .identity : CGAffineTransform(translationX:0,y:-10)
        layoutIfNeeded()
        move(0.46,0.12)
        KeyMotion.spring(0.46,0.12) { self.answer.transform = .identity; if !KeyMotion.still { self.pad.transform = CGAffineTransform(translationX:0,y:22).scaledBy(x:0.965,y:0.94) } }
        KeyMotion.fade(0.14) { self.pad.alpha = 0 }
        KeyMotion.fade(0.24) { self.answer.alpha = 1 }
    }
    func pull(_ y:CGFloat,_ speed:CGFloat,_ done:Bool) {
        guard talk == .answer else { return }
        let room = max(1,bounds.height - metrics.bar)
        // The bottom edge follows the finger back up toward the line.
        pulledDown = min(room,y)
        let part = pulledDown / room
        if done {
            if part > 0.32 || speed > 700 { feedback(.select); close(speed:abs(speed) / room); return }
            pulledDown = 0
            move(0.4,0.18,abs(speed) / room)
            KeyMotion.spring(0.4,0.18) { self.answer.alpha = 1; self.pad.alpha = 0 }
            return
        }
        shapeSurface()
        answer.alpha = max(0,1 - part * 2.2)
        pad.alpha = max(0,part * 1.4 - 0.2)
    }
    func lineTapped() {
        guard talk == .answer else { return }
        if case .running = desk.phase { return }
        if case .asking = desk.phase { return }
        feedback(.select)
        draft = answer.draft; part = answer.part
        talk = .line
        showKeys()
        type(into:field)
        bar.typing = true
        placeLine()
        settleLine()
    }
    func placeLine() {
        guard talk != .closed else { return }
        let chosen = talk == .answer ? answer.part : part
        let words = searching ? KeyWords.say("Search emoji") : seeking ? KeyWords.say("Search GIPHY") : reading ? KeyWords.say("Reading the picture") : !chosen.isEmpty ? KeyWords.say("Change “%@”",String(chosen.prefix(24)))
            : talk == .answer || !draft.isEmpty ? KeyWords.say("Change it or ask more") : !shared.isEmpty || sharedPicture ? KeyWords.say("What would you like to say?") : KeyWords.say("Ask %@",dot?.name ?? "Dot")
        let some = !field.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || !field.shown.marked.isEmpty
        let material = draft.isEmpty && (!shared.isEmpty || sharedPicture || !source.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        bar.line(field.shown,placeholder:words,ready:searching ? !bar.items.isEmpty : seeking ? some : !reading && talk == .line && (some || material))
    }
    func switchDot(_ step:Int) {
        let all = KeyboardShare.dots
        guard all.count > 1, !seeking, let dot, let at = all.firstIndex(where:{ $0.id == dot.id }) else { return }
        choose(all[(at + step + all.count) % all.count])
    }
    func choose(_ next:KeyboardShare.Dot) {
        dotID = next.id
        feedback(.select)
        rebuild()
        placeLine()
        UIAccessibility.post(notification:.announcement,argument:next.name)
    }
    @objc private func holdNeedle(_ hold:UILongPressGestureRecognizer) {
        let all = KeyboardShare.dots
        guard hold.state == .began, allowed, all.count > 1, talk != .answer else { return }
        feedback(.open)
        list(all.map { dot in (dot.name,"dot." + dot.id,dot.id == self.dot?.id,{ [weak self] in self?.choose(dot); self?.open() }) },top:true)
    }

    // MARK: What is brought in

    /// iOS shows its own notice when the clipboard is read, so this happens only after the tap.
    func bring() {
        guard talk == .line, !searching, !seeking else { return }
        feedback(.action)
        guard host?.access == true else { note("Allow Full Access to bring in what you copied."); return }
        let board = UIPasteboard.general
        if board.hasImages, let data = Self.picture(board) { take(data); return }
        guard let text = board.string?.trimmingCharacters(in:.whitespacesAndNewlines), !text.isEmpty else { note("Copy a message or a screenshot first."); return }
        shared = String(text.suffix(12000)); sharedPicture = false
        draft = ""; part = ""
        feedback(.placed)
        placeLine()
        if asksAtOnce { asksAtOnce = false; submit(); return }
        UIAccessibility.post(notification:.announcement,argument:KeyWords.say("What would you like to say?"))
    }
    static func picture(_ board:UIPasteboard) -> Data? {
        for type in ["public.png","public.jpeg","public.heic"] { if let data = board.data(forPasteboardType:type) { return data } }
        return board.image?.jpegData(compressionQuality:0.85)
    }
    func take(_ data:Data) {
        draft = ""; part = ""
        // The app reads it when it runs the model anyway, or when there is too little memory here.
        guard case .here = WritingRoute.pick(settings,access:true), ChatReader.fits else {
            sharedPicture = ChatReader.leave(data); shared = ""
            if sharedPicture { feedback(.placed); placeLine(); if asksAtOnce { asksAtOnce = false; submit() } } else { note("That picture could not be read.") }
            return
        }
        reading = true
        bar.canBring = false
        surface.thinking = true
        placeLine()
        Task { [weak self] in
            let text = await ChatReader.read(data)
            guard let self, reading else { return }
            reading = false
            surface.thinking = false
            bar.canBring = true
            guard !text.isEmpty else { note("There were no words in that picture."); return }
            shared = text; sharedPicture = false
            feedback(.placed)
            placeLine()
            if asksAtOnce { asksAtOnce = false; submit() }
        }
    }
    /// A short message in the line itself. The next key takes it away.
    func note(_ key:String) {
        let words = KeyWords.say(key)
        asksAtOnce = false
        bar.tools = []
        bar.line(("","",""),placeholder:words,ready:false)
        UIAccessibility.post(notification:.announcement,argument:words)
    }

    // MARK: Asking

    func submit() {
        if bar.running { desk.cancel(); stopped(); return }
        guard talk != .closed, !reading else { return }
        if searching { if let first = bar.items.first { picked(first) }; return }
        session.finish()
        let entry = field.text.trimmingCharacters(in:.whitespacesAndNewlines)
        if seeking { if !entry.isEmpty { feedback(.select); seek(entry) }; return }
        let material = !shared.isEmpty || sharedPicture || !source.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        guard !entry.isEmpty || (material && draft.isEmpty) else { return }
        if let last = desk.task, last.kind == .help, !answer.answer.drafts.isEmpty { turns.append(.init(request:last.request,answer:answer.answer.drafts.joined(separator:"\n"))) }
        feedback(.open)
        run(task(entry))
        field.set("")
    }
    func stopped() {
        surface.thinking = false
        bar.running = false
        guard talk == .answer else { return }
        talk = .line
        showKeys()
        type(into:field)
        bar.typing = true
        placeLine()
        settleLine()
    }
    func task(_ entry:String) -> WritingTask {
        var task = WritingTask(kind:.help,request:entry,language:session.mode.region,dot:dot?.instruction ?? "")
        let full = host?.access == true
        var context = KeyboardContext()
        if source.chosen { context.selected = source.text } else {
            context.after = source.after
            context.before = String(source.text.dropLast(source.after.count))
        }
        context.shared = shared; context.picture = sharedPicture
        if !settings.incognito { context.people = KeyboardPeople.all(shared:full) }
        if full, !settings.shares.isEmpty { context.day = KeyboardDay.current }
        context.field = switch host?.keyboard ?? .default { case .webSearch: "web search"; case .emailAddress: "email address"; case .URL: "web address"; case .twitter: "public post"; default: host?.enter == .search ? "search" : "" }
        task.context = context
        task.turns = Array(turns.suffix(4))
        task.draft = draft; task.part = part
        if settings.learnsStyle, settings.learns, !settings.incognito { task.style = habits.snapshot.style.summary }
        return task
    }
    func run(_ task:WritingTask) {
        desk.incognito = settings.incognito
        desk.shared = host?.access == true
        if task.context.picture { desk.leave(task); return }
        switch WritingRoute.pick(settings,access:host?.access == true) {
        case .here: desk.start(task)
        case .app: desk.leave(task)
        case .none(let why): desk.fail(task,KeyWords.say(why))
        }
    }
    func showDesk() {
        guard let task = desk.task, desk.phase != .idle else { return }
        var running = false; if case .running = desk.phase { running = true }
        if case .done = desk.phase, surface.thinking { feedback(.placed) }
        showAnswer()
        surface.thinking = running
        bar.running = running
        refreshBar()
        answer.show(desk.phase,doing:desk.doing,canReplace:task.kind != .tidy && !source.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,tidy:task.kind == .tidy)
        placeLine()
    }

    // MARK: One tap

    func quickTools() -> [QuickTool] {
        if searching || seeking || reading { return [] }
        switch talk {
        case .answer:
            guard case .done = desk.phase, desk.task?.kind != .tidy, allowed else { return [] }
            return QuickTool.refining
        case .line where !draft.isEmpty: return QuickTool.refining
        case .line where !shared.isEmpty || sharedPicture: return []
        default: break
        }
        guard page != .emoji, page != .clips, let target = host?.target else { return [] }
        var place = QuickTool.Place()
        let chosen = talk == .closed ? target.selected : source.chosen ? source.text : ""
        place.chosen = !chosen.isEmpty
        place.text = place.chosen ? chosen : talk == .closed ? target.before + target.after : source.text
        place.asks = allowed
        place.access = host?.access == true
        place.calendar = place.access && settings.shares.contains("calendar") && KeyboardDay.current?.calendar == true
        place.phrases = !settings.phrases.isEmpty && talk == .closed
        place.voice = settings.features.contains(.voice) && talk == .closed
        return QuickTool.offered(place)
    }
    func quick(_ tool:QuickTool) {
        feedback(.action)
        modeList.isHidden = true
        if talk == .closed { expand(false); session.finish(); hint.stop(); suggested = nil; read() }
        let base = talk == .answer ? answer.draft : draft.isEmpty ? source.text : draft
        switch tool {
        case .letters: apply(QuickTool.recase(base,locale:Locale(identifier:session.mode.region)),replace:true)
        case .copy:
            UIPasteboard.general.string = base
            keep(base)
            feedback(.placed)
            UIAccessibility.post(notification:.announcement,argument:KeyWords.say("Copied"))
        case .phrases: showClips()
        case .dictate: dictate()
        case .reply:
            if talk == .closed { open() }
            asksAtOnce = true
            bring()
        case .free: freeTimes()
        case .explain: run(task("Explain briefly what the text means. Answer in " + (Locale(identifier:"en").localizedString(forIdentifier:Locale.preferredLanguages.first ?? "en") ?? "English") + "."))
        case .fix: proofread(base)
        case .translate:
            let own = settings.active.map(\.language)
            list(QuickTool.targets(for:base,own:own,all:KeyboardCatalog.languages).map { language in
                let name = Locale(identifier:language).localizedString(forIdentifier:language) ?? language
                return (name,"translate." + language,false,{ [weak self] in self?.change(base,QuickTool.translation(into:language)) })
            },top:true)
        default: if let request = tool.request { change(base,request,inserts:tool == .goOn) }
        }
    }
    private func change(_ text:String,_ request:String,inserts:Bool = false) {
        feedback(.open)
        var task = WritingTask(kind:.change,text:text,request:request,language:session.mode.region)
        task.inserts = inserts
        run(task)
    }
    /// The writing model reads the whole text. Without one the word list still finds slips.
    private func proofread(_ text:String) {
        let task = WritingTask(kind:.proofread,text:text,language:session.mode.region), route = WritingRoute.pick(settings,access:host?.access == true)
        if case .here = route { run(task); return }
        let better = session.proof(text)
        if better != text { desk.arrive(task,KeyboardAnswer(drafts:[better],replaces:true)); return }
        if case .app = route { run(task) } else { desk.fail(task,KeyWords.say("No spelling mistakes were found.")) }
    }
    private func freeTimes() {
        var task = WritingTask(kind:.help,language:session.mode.region)
        task.inserts = true
        let form = DateIntervalFormatter()
        form.locale = Locale(identifier:session.mode.region)
        form.dateTemplate = "EEEMMMdjm"
        let free = KeyboardDay.current?.free(from:Date(),to:Date().addingTimeInterval(7 * 86400)).prefix(6).map { form.string(from:$0.from,to:$0.to) } ?? []
        if free.isEmpty { desk.fail(task,KeyWords.say("There is no free hour in the next seven days.")) } else { desk.arrive(task,KeyboardAnswer(drafts:[free.joined(separator:"\n")])) }
    }

    // MARK: Using an answer

    func apply(_ text:String,replace:Bool) {
        guard let target = host?.target else { return }
        feedback(.placed)
        let source = source, words = text
        close()
        guard replace else {
            // Insert never overwrites. A selection is stepped over first.
            if source.chosen { target.unselect() }
            let lead = !session.mode.isDense && target.before.last.map { $0.isLetter || $0.isNumber || ".,!?".contains($0) } == true ? " " : ""
            target.insert(lead + words)
            finish(Applied(added:lead + words,original:""))
            return
        }
        if source.chosen {
            target.insert(words)
            finish(Applied(added:words,original:source.text))
            return
        }
        Task { [weak self] in
            // The cursor goes to the end of what was read, then exactly that is taken away.
            if !source.after.isEmpty { target.move(source.after.count) }
            for _ in 0..<12 where !target.before.hasSuffix(source.text) { try? await Task.sleep(for:.milliseconds(30)) }
            guard let self else { return }
            guard target.before.hasSuffix(source.text) else {
                // The text changed meanwhile. Nothing is removed that was not read.
                target.insert(words)
                finish(Applied(added:words,original:""))
                return
            }
            for _ in 0..<source.text.count { target.deleteBackward() }
            target.insert(words)
            finish(Applied(added:words,original:source.text))
        }
    }
    func finish(_ change:Applied) {
        applied = change
        hint.stop()
        rebuild()
        UIAccessibility.post(notification:.announcement,argument:KeyWords.say("Inserted. Undo is in the suggestion bar."))
    }
    func undo() {
        guard let change = applied, let target = host?.target else { return }
        applied = nil
        if target.before.hasSuffix(change.added) {
            for _ in 0..<change.added.count { target.deleteBackward() }
            target.insert(change.original)
        }
        rebuild()
        session.refresh()
    }

    // MARK: Trips to the app

    func dictate() {
        session.finish()
        read()
        let task = WritingTask(kind:.tidy,language:session.mode.region)
        if host?.access == true { desk.leave(task) } else { desk.fail(task,KeyWords.say("Dictation happens in Veloxity. Allow Full Access so the words can come back here.")) }
    }
    func leave() -> URL? {
        guard let task = desk.task else { return nil }
        let trip = Handoff(task.kind == .tidy ? .dictate(language:session.mode.region) : .write(task))
        guard trip.save() else { desk.fail(task,KeyWords.say("Allow Full Access to pass text to Veloxity.")); return nil }
        return trip.link
    }
    /// Shows what the app wrote while the keyboard was away, and removes it from the shared folder.
    func pickUp() {
        guard host?.access == true, let trip = Handoff.current() else { return }
        let task:WritingTask
        switch trip.work { case .write(let work): task = work; case .dictate(let language): task = WritingTask(kind:.tidy,language:language); case .settings: return }
        switch trip.state {
        case .waiting: return
        case .done(let results):
            Handoff.clear()
            read()
            // It may take the place of the text only while that is still the same.
            let same = task.replaces && source.text == task.text
            if !same { source.text = source.chosen ? source.text : "" }
            desk.arrive(task,KeyboardAnswer(drafts:results,replaces:same))
        case .answered(let found):
            Handoff.clear()
            read()
            // The field may hold other words by now. Then the answer can only be inserted.
            if !source.text.contains(task.context.text) || task.context.isEmpty { source = Source(text:"",chosen:source.chosen,after:"") }
            desk.arrive(task,found)
        case .failed(let why): Handoff.clear(); desk.fail(task,why)
        }
    }
}

/// Copied text, kept only when someone turned the clipboard list on.
enum ClipStore {
    struct Item:Codable { let text:String, at:Date }
    private static var url:URL? { KeyboardShare.folder?.appending(path:"clips.json") }
    static func read(_ settings:KeyboardSettings,access:Bool) -> [String] {
        guard settings.clipboard, !settings.incognito, access, let url, let data = try? Data(contentsOf:url), let items = try? JSONDecoder().decode([Item].self,from:data) else { return [] }
        // An hour, like most things that are copied to be pasted soon.
        return items.filter { Date().timeIntervalSince($0.at) < 3600 }.map(\.text)
    }
    static func write(_ texts:[String],_ settings:KeyboardSettings,access:Bool) {
        guard settings.clipboard, !settings.incognito, access, let url else { return }
        if let data = try? JSONEncoder().encode(texts.map { Item(text:$0,at:Date()) }) { try? data.write(to:url,options:[.atomic,.completeFileProtection]) }
    }
    static func clear() { if let url { try? FileManager.default.removeItem(at:url) } }
}

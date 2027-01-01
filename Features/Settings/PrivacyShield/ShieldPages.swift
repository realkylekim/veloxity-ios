import SwiftUI

/// Settings, Intelligence, Privacy Shield.
@MainActor enum ShieldRoom {
    static var heading:String { ShieldWords.say("Privacy Shield") }
    static var detail:String { ShieldStore.shared.read(); return ShieldStore.shared.settings.mode.title }
    static func show(_ host:UIViewController,at room:AIRoom? = nil,changed:(()->Void)? = nil) {
        ShieldStore.shared.read(); ProviderStore.shared.read()
        weak var page:UIViewController?
        let one = UIHostingController(rootView:ShieldNavigation(start:room) { page?.dismiss(animated:true) { changed?() } }); one.view.backgroundColor = TideTheme.paper.color; page = one
        host.present(one.asPage(),animated:true)
    }
    /// Shown once, when an outside model is about to be used for the first time.
    static let met = "privacyShield.met"
    static func introduce(_ host:UIViewController) {
        guard !UserDefaults.standard.bool(forKey:met) else { return }
        UserDefaults.standard.set(true,forKey:met)
        weak var page:UIViewController?
        let one = SheetKit.host(ShieldIntro(done:{ page?.dismiss(animated:true) },more:{ page?.dismiss(animated:true) { show(host) } })); page = one
        host.present(one,animated:true)
    }
    @ViewBuilder static func page(_ room:AIRoom) -> some View {
        switch room {
        case .shieldKinds: ShieldKinds()
        case .shieldWords: ShieldOwnWords()
        case .shieldTrusted: ShieldTrusted()
        case .shieldEach: ShieldEach()
        case .shieldActivity: ShieldActivityPage()
        case .shieldMaps: ShieldMaps()
        case .shieldLab: ShieldLab()
        default: ShieldHome()
        }
    }
}

private struct ShieldNavigation:View {
    let close:()->Void
    @State private var path:[AIRoom]
    init(start:AIRoom?,close:@escaping ()->Void) { self.close = close; _path = State(initialValue:start.map { [$0] } ?? []) }
    var body:some View {
        GeometryReader { box in
            if box.size.width >= 820 {
                HStack(spacing:0) {
                    ShieldHome(chosen:path.first ?? .shieldLab).environment(\.roomBack,.init(closes:true,go:close)).environment(\.roomGo) { path = [$0] }.environment(\.roomQuiet,true).frame(width:min(460,box.size.width * 0.46))
                    SheetKit.line.frame(width:1).ignoresSafeArea()
                    ShieldRoom.page(path.first ?? .shieldLab).environment(\.roomBack,nil).id(path.first).frame(maxWidth:.infinity)
                }
            } else {
                NavigationStack(path:$path) {
                    ShieldHome().environment(\.roomBack,.init(closes:true,go:close))
                        .navigationDestination(for:AIRoom.self) { ShieldRoom.page($0).environment(\.roomBack,.init { if !path.isEmpty { path.removeLast() } }) }
                }.environment(\.roomGo) { path.append($0) }
            }
        }.background(SheetKit.paper.ignoresSafeArea())
    }
}

/// The first meeting: the film, and what to expect.
struct ShieldIntro:View {
    let done:()->Void, more:()->Void
    @State private var script:ShieldScript?
    var body:some View {
        VStack(spacing:0) {
            if let script { ShieldFilm(script:script) } else { Color.clear }
            VStack(spacing:10) {
                RoomButton(title:ShieldWords.say("Continue"),action:done)
                RoomButton(title:ShieldWords.say("Settings and details"),quiet:true,action:more)
            }.padding(.horizontal,24).padding(.top,10).padding(.bottom,18).frame(maxWidth:480)
        }.padding(.top,18).background(SheetKit.paper.ignoresSafeArea()).foregroundStyle(SheetKit.ink).tint(SheetKit.tint)
        .task { script = await Task.detached { ShieldStudio.script() }.value }
    }
}

struct ShieldHome:View {
    var chosen:AIRoom?
    @Environment(\.roomGo) private var go
    @State private var script:ShieldScript?
    @State private var clearing = false
    @AppStorage("privacyShield.watched") private var watched = false
    private var store:ShieldStore { .shared }
    var body:some View {
        let s = store.settings
        RoomPage(ShieldRoom.heading) {
            Group { if let script { ShieldFilm(script:script,starts:!watched) } else { Color.clear } }.frame(height:560).padding(.horizontal,-20).onDisappear { watched = true }
            Plate { RoomRow("hand.tap",ShieldWords.say("Try it"),detail:ShieldWords.say("With words of your own")) { go(.shieldLab) }.background(mark(.shieldLab)) }
            Plate(title:ShieldWords.say("Protection"),note:s.mode.note) {
                ForEach(ShieldMode.allCases.filter { $0 != .off } + [.off],id:\.self) { mode in
                    if mode != .automatic { PlateLine() }
                    PlateRow(title:mode.title,action:{ store.change { $0.mode = mode } }) { if s.mode == mode { Mark(name:"checkmark",size:17).foregroundStyle(SheetKit.tint) } }.accessibilityAddTraits(s.mode == mode ? .isSelected : [])
                }
            }
            Plate {
                RoomRow("eye.slash",ShieldWords.say("What is covered"),value:s.mode == .custom ? L10n.number(s.kinds.count) : s.mode.title) { go(.shieldKinds) }.background(mark(.shieldKinds)); PlateLine(inset:54)
                RoomRow("character",ShieldWords.say("Your own words"),value:s.words.isEmpty ? "" : L10n.number(s.words.count)) { go(.shieldWords) }.background(mark(.shieldWords)); PlateLine(inset:54)
                RoomRow("checkmark.seal",ShieldWords.say("Trusted providers"),value:s.trusted.isEmpty ? "" : L10n.number(s.trusted.count)) { go(.shieldTrusted) }.background(mark(.shieldTrusted)); PlateLine(inset:54)
                RoomRow("slider.horizontal.3",ShieldWords.say("Different for some"),detail:ShieldWords.say("Its own protection for a provider or a Dot")) { go(.shieldEach) }.background(mark(.shieldEach))
            }
            Plate {
                flag("Show me before sending",\.previews); PlateLine()
                flag("Bring my details back in answers",\.restores)
            }
            Plate(note:ShieldWords.say("Each conversation, Dot and provider has stand-ins of its own. What turns them back is encrypted on this device and goes nowhere else.")) {
                RoomRow("clock",ShieldWords.say("What was covered")) { go(.shieldActivity) }.background(mark(.shieldActivity)); PlateLine(inset:54)
                RoomRow("lock",ShieldWords.say("Kept on this device")) { go(.shieldMaps) }.background(mark(.shieldMaps)); PlateLine(inset:54)
                PlateRow(icon:"trash",title:ShieldWords.say("Remove all stand-ins"),destructive:true) { clearing = true }
            }
            Text(ShieldWords.say("Covered is not the same as anonymous. Someone who knows you could still recognise you by what a message is about, and nothing finds every private detail. Look at what goes out when it matters."))
                .font(.face(.footnote)).foregroundStyle(SheetKit.soft).padding(.horizontal,16)
        }
        .task { store.read(); if script == nil { script = await Task.detached { ShieldStudio.script() }.value } }
        .confirmationDialog(ShieldWords.say("Remove all stand-ins?"),isPresented:$clearing,titleVisibility:.visible) {
            Button(ShieldWords.say("Remove"),role:.destructive) { store.clear() }
        } message:{ Text(ShieldWords.say("Your conversations stay as they are. New messages get new stand-ins.")) }
    }
    private func mark(_ room:AIRoom) -> Color { chosen == room ? SheetKit.ink.opacity(0.07) : .clear }
    private func flag(_ title:String,_ path:WritableKeyPath<ShieldSettings,Bool>) -> some View {
        PlateRow(title:ShieldWords.say(title)) { Toggle("",isOn:Binding(get:{ store.settings[keyPath:path] },set:{ on in store.change { $0[keyPath:path] = on } })).labelsHidden().accessibilityLabel(ShieldWords.say(title)) }
    }
}

struct ShieldKinds:View {
    private var store:ShieldStore { .shared }
    private let groups:[(String,[ShieldKind])] = [("People",[.person,.birthday,.identity,.health]),("Contact and places",[.email,.phone,.address,.coordinates]),("Work",[.organization,.project]),
        ("Money",[.bank,.card]),("Technology",[.credential,.host,.ip,.device]),("Time",[.date])]
    var body:some View {
        let s = store.settings
        RoomPage(ShieldWords.say("What is covered")) {
            if s.mode != .custom { Text(ShieldWords.say("Change one of these and the protection becomes your choice.")).font(.face(.callout)).foregroundStyle(SheetKit.soft).padding(.horizontal,16) }
            ForEach(groups,id:\.0) { group in
                Plate(title:ShieldWords.say(group.0)) {
                    ForEach(group.1,id:\.self) { kind in
                        if kind != group.1.first { PlateLine(inset:54) }
                        PlateRow(icon:kind.icon,title:kind.title,detail:kind == .credential ? ShieldWords.say("Always covered") : "") {
                            Toggle("",isOn:Binding(get:{ kind == .credential || covers(s,kind) },set:{ on in store.change { now in
                                if now.mode != .custom { now.kinds = Set(ShieldKind.allCases.filter { covers(now,$0) }); now.mode = .custom }
                                if on { now.kinds.insert(kind) } else { now.kinds.remove(kind) }
                            } })).labelsHidden().disabled(kind == .credential).accessibilityLabel(kind.title)
                        }
                    }
                }
            }
        }
    }
    /// What the other modes do, told by the switches.
    private func covers(_ s:ShieldSettings,_ kind:ShieldKind) -> Bool { switch s.mode { case .off: false; case .automatic: kind != .date; case .strict,.localOnly: true; case .custom: s.kinds.contains(kind) } }
}

struct ShieldOwnWords:View {
    @State private var editing:ShieldWord?
    private var store:ShieldStore { .shared }
    var body:some View {
        RoomPage(ShieldWords.say("Your own words")) {
            Text(ShieldWords.say("Nicknames, code names, anything only you would know is private. They are always covered, in every conversation.")).font(.face(.callout)).foregroundStyle(SheetKit.soft).padding(.horizontal,16)
            Plate {
                ForEach(store.settings.words) { word in
                    PlateRow(icon:word.kind.icon,title:word.text,detail:word.instead.isEmpty ? word.kind.title : ShieldWords.say("Becomes “%@”",word.instead),action:{ editing = word }); PlateLine(inset:54)
                }
                PlateRow(icon:"plus",title:ShieldWords.say("Add a word")) { editing = ShieldWord() }
            }
        }
        .sheet(item:$editing) { word in
            WordSheet(word:word,old:store.settings.words.contains { $0.id == word.id }) { new in
                store.change { s in s.words.removeAll { $0.id == word.id }; if let new { s.words.append(new) } }; editing = nil
            } close:{ editing = nil }
        }
    }
    private struct WordSheet:View {
        @State var word:ShieldWord
        let old:Bool, save:(ShieldWord?)->Void, close:()->Void
        private var works:Bool { let t = word.text.trimmingCharacters(in:.whitespacesAndNewlines); return !t.isEmpty && (!word.pattern || (try? NSRegularExpression(pattern:t)) != nil) }
        var body:some View {
            SheetPage(title:ShieldWords.say(old ? "Your word" : "Add a word"),close:close) {
                Plate(note:word.pattern && !word.text.isEmpty && !works ? ShieldWords.say("This pattern can’t be read. Check its brackets.") : nil) {
                    RoomField(title:ShieldWords.say(word.pattern ? "Pattern" : "Word or phrase"),text:$word.text,code:word.pattern); PlateLine()
                    PlateRow(title:ShieldWords.say("Kind")) { Choice(ShieldWords.say("Kind"),selection:$word.kind) { ForEach([ShieldKind.custom,.person,.organization,.project,.address,.host],id:\.self) { Text($0.title).tag($0) } } }; PlateLine()
                    RoomField(title:ShieldWords.say("Stands there instead"),hint:ShieldWords.say("Something fitting is made up"),text:$word.instead); PlateLine()
                    PlateRow(title:ShieldWords.say("Regular expression")) { Toggle("",isOn:$word.pattern).labelsHidden().accessibilityLabel(ShieldWords.say("Regular expression")) }
                }
                VStack(spacing:10) {
                    RoomButton(title:ShieldWords.say("Save")) { var one = word; one.text = one.text.trimmingCharacters(in:.whitespacesAndNewlines); save(one) }.disabled(!works).opacity(works ? 1 : 0.45)
                    if old { RoomButton(title:ShieldWords.say("Remove"),quiet:true,destructive:true) { save(nil) } }
                }
            }
        }
    }
}

struct ShieldTrusted:View {
    private var store:ShieldStore { .shared }
    var body:some View {
        let all = ProviderStore.shared.state.providers
        RoomPage(ShieldWords.say("Trusted providers")) {
            Text(ShieldWords.say("They get your words as you wrote them. This fits a server of your own. Passwords and keys stay covered.")).font(.face(.callout)).foregroundStyle(SheetKit.soft).padding(.horizontal,16)
            Plate {
                if all.isEmpty { PlateRow(title:aiText("No provider yet")) }
                ForEach(all) { p in
                    if p.id != all.first?.id { PlateLine(inset:54) }
                    HStack(spacing:14) {
                        BrandMark(p).frame(width:24)
                        VStack(alignment:.leading,spacing:3) { Text(p.name).font(.face(.body)); Text(p.reach.title).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }.frame(maxWidth:.infinity,alignment:.leading)
                        Toggle("",isOn:Binding(get:{ store.settings.trusted.contains(p.id) },set:{ on in store.change { if on { $0.trusted.insert(p.id) } else { $0.trusted.remove(p.id) } } })).labelsHidden().accessibilityLabel(p.name)
                    }.padding(.horizontal,16).padding(.vertical,13)
                }
            }
        }
    }
}

struct ShieldEach:View {
    @State private var dots:[(id:String,name:String)] = [(PersonalSettings.main,BotProfile.current.name),(PersonalSettings.companion,aiText("Companions"))]
    private var store:ShieldStore { .shared }
    var body:some View {
        let all = ProviderStore.shared.state.providers
        RoomPage(ShieldWords.say("Different for some")) {
            Text(ShieldWords.say("A conversation goes before a Dot, a Dot before a provider. You set a conversation from the shield beside its message field.")).font(.face(.callout)).foregroundStyle(SheetKit.soft).padding(.horizontal,16)
            if !all.isEmpty {
                Plate(title:aiText("Providers")) {
                    ForEach(all) { p in if p.id != all.first?.id { PlateLine(inset:54) }; row(p.name,\.providers,p.id) { BrandMark(p) } }
                }
            }
            Plate(title:ShieldWords.say("Dots")) {
                ForEach(dots,id:\.id) { dot in if dot.id != dots.first?.id { PlateLine(inset:54) }; row(dot.name,\.dots,CustomProvider.dot(dot.id)) { Mark(name:"companion",size:23) } }
            }
        }.task { for dot in await ComputerDots.dots() where !dots.contains(where:{ $0.id == dot.id }) { dots.append(dot) } }
    }
    private func row<L:View>(_ name:String,_ path:WritableKeyPath<ShieldSettings,[UUID:ShieldMode]>,_ id:UUID,@ViewBuilder _ lead:()->L) -> some View {
        HStack(spacing:14) {
            lead().frame(width:24); Text(name).font(.face(.body)).frame(maxWidth:.infinity,alignment:.leading)
            ShieldModeChoice(title:name,mode:Binding(get:{ store.settings[keyPath:path][id] },set:{ new in store.change { $0[keyPath:path][id] = new } }))
        }.padding(.horizontal,16).padding(.vertical,8).frame(minHeight:54)
    }
}
struct ShieldModeChoice:View {
    let title:String
    @Binding var mode:ShieldMode?
    var body:some View {
        Choice(title,selection:$mode) {
            Text(ShieldWords.say("Like everything else")).tag(ShieldMode?.none)
            ForEach(ShieldMode.allCases,id:\.self) { Text($0.title).tag(ShieldMode?.some($0)) }
        }
    }
}

struct ShieldActivityPage:View {
    @State private var rows:[AIJournal.Entry]?
    var body:some View {
        RoomPage(ShieldWords.say("What was covered")) {
            if let rows {
                if rows.isEmpty { Text(ShieldWords.say("Nothing was covered yet.")).font(.face(.callout)).foregroundStyle(SheetKit.soft).frame(maxWidth:.infinity).padding(.vertical,40) }
                else {
                    Plate(note:ShieldWords.say("Only kinds and numbers are written down here, never the words.")) {
                        LazyVStack(spacing:0) {
                            ForEach(Array(rows.enumerated()),id:\.offset) { at,one in
                                if at > 0 { PlateLine(inset:54) }
                                HStack(alignment:.top,spacing:14) {
                                    Group { if let p = ProviderStore.shared.state.provider(one.provider) { BrandMark(p) } else { Mark(name:"network",size:22) } }.frame(width:24)
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(one.shielded.keys.sorted { $0.rawValue < $1.rawValue }.map { $0.title + " " + L10n.number(one.shielded[$0] ?? 0) }.joined(separator:"\n")).font(.face(.body))
                                        Text(one.model + "\n" + L10n.date(one.date)).font(.face(.footnote)).foregroundStyle(SheetKit.soft)
                                    }.frame(maxWidth:.infinity,alignment:.leading)
                                }.padding(.horizontal,16).padding(.vertical,12)
                            }
                        }
                    }
                }
            }
        }.task { rows = ((try? await AIHub.shared.engine().journal.entries) ?? []).filter { !$0.shielded.isEmpty }.suffix(300).reversed() }
    }
}

/// Mappings by conversation. Their words are not shown here, only how many there are.
struct ShieldMaps:View {
    @State private var rows:[(scope:ShieldScope,counts:[ShieldKind:Int],used:Date)] = []
    private var store:ShieldStore { .shared }
    var body:some View {
        RoomPage(ShieldWords.say("Kept on this device")) {
            Plate(title:ShieldWords.say("Keep stand-ins"),note:ShieldWords.say("Counted from when a conversation was last used. After that the same details get new stand-ins.")) {
                PlateRow(title:ShieldWords.say("Kept for")) {
                    Choice(ShieldWords.say("Kept for"),selection:Binding(get:{ store.settings.days },set:{ n in store.change { $0.days = n } })) { ForEach([7,30,90,365],id:\.self) { Text(ShieldWords.say("%@ days",L10n.number($0))).tag($0) } }
                }
            }
            if rows.isEmpty { Text(ShieldWords.say("Nothing is kept.")).font(.face(.callout)).foregroundStyle(SheetKit.soft).frame(maxWidth:.infinity).padding(.vertical,30) }
            else {
                Plate {
                    ForEach(Array(rows.enumerated()),id:\.offset) { at,one in
                        if at > 0 { PlateLine(inset:54) }
                        HStack(spacing:14) {
                            Group { if let p = ProviderStore.shared.state.provider(one.scope.provider) { BrandMark(p) } else { Mark(name:"network",size:22) } }.frame(width:24)
                            VStack(alignment:.leading,spacing:3) {
                                Text(ShieldWords.say("%@ details",L10n.number(one.counts.values.reduce(0,+)))).font(.face(.body))
                                Text(ShieldWords.say("Last used %@",L10n.date(one.used))).font(.face(.footnote)).foregroundStyle(SheetKit.soft)
                            }.frame(maxWidth:.infinity,alignment:.leading)
                            if let id = one.scope.conversation {
                                Button { ShieldStore.forget(id); rows.removeAll { $0.scope.conversation == id }; TouchFeedback.shared.play(.delete) } label:{ Mark(name:"trash",size:19).foregroundStyle(.red).frame(width:44,height:44) }.accessibilityLabel(ShieldWords.say("Remove"))
                            }
                        }.padding(.leading,16).padding(.trailing,6).padding(.vertical,6)
                    }
                }
            }
        }.task { rows = (await store.shield?.vault.summary() ?? []).sorted { $0.used > $1.used } }
    }
}

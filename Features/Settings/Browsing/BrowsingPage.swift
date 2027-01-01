import SwiftUI
import UIKit
import WebKit

private func say(_ key:String) -> String { BrowserAgent.say(key) }

/// A settings row drawn with SwiftUI, for what a plain row cannot hold.
final class HostCell:UITableViewCell {
    init<V:View>(_ view:V) {
        super.init(style:.default,reuseIdentifier:nil)
        backgroundColor = .clear
        selectionStyle = .none
        contentConfiguration = UIHostingConfiguration {
            // The table gives a page its new height a moment late. What is in it stays at the top meanwhile.
            view.tint(SheetKit.tint).foregroundStyle(SheetKit.ink).frame(maxHeight:.infinity,alignment:.top)
        }.margins(.horizontal,16).margins(.top,0).margins(.bottom,26)
    }
    required init?(coder:NSCoder) { fatalError() }
}
/// The surface settings rows sit on.
struct Slab<Content:View>:View {
    var note = ""
    @ViewBuilder let content:Content
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            VStack(spacing:0) { content }.frame(maxWidth:.infinity,alignment:.leading)
                .background(Color(uiColor:TideTheme.slab.color),in:.rect(cornerRadius:SettingCell.radius,style:.continuous))
            if !note.isEmpty { Text(note).font(.face(.footnote)).foregroundStyle(SheetKit.soft).padding(.horizontal,18).fixedSize(horizontal:false,vertical:true) }
        }
    }
}

/// Settings, Browsing. How far the assistant may go on the web, and what is kept of it.
extension NativeWorkspace {
    static func name(_ mode:BrowserMode) -> String {
        let key = switch mode { case .disabled: "Off"; case .ask: "Ask every time"; case .read: "Search and read"; case .interactive: "Use pages"; case .autonomous: "On its own" }
        return say(key)
    }
    private static func about(_ mode:BrowserMode) -> String {
        let key = switch mode {
        case .disabled: "Dot never goes online to look something up."
        case .ask: "Dot asks before it opens the browser for an answer."
        case .read: "Dot searches, opens and reads public pages without asking."
        case .interactive: "Dot may also press buttons and fill in fields. Anything with an effect outside the page waits for your yes."
        case .autonomous: "Dot finishes tasks with several steps on the sites you allow. Signing in, paying, sending, posting and deleting still wait for you."
        }
        return say(key)
    }
    /// A page one level down. Its rows are made again when someone comes back to it.
    func webPage(_ page:String,_ title:String,_ rows:[Row]) {
        showSettings(page,rows)
        heading.text = title
    }
    /// Shows a page again without moving it.
    private func again(_ make:()->Void) {
        let place = table.contentOffset
        make()
        table.layoutIfNeeded()
        table.setContentOffset(place,animated:false)
    }
    func webFlag(_ title:String,_ on:Bool,note:String? = nil,group:String? = nil,footer:String? = nil,_ write:@escaping (Bool)->Void) -> Row {
        Row(title:title,detail:L10n.string(on ? "On" : "Off",table:.common),toggle:on,action:{ [weak self] in
            guard let self, let index = rows.firstIndex(where:{ $0.title == title && $0.toggle != nil }), let old = rows[index].toggle else { return }
            write(!old)
            // The page may have been made again while the change was written.
            guard rows.indices.contains(index), rows[index].title == title else { return }
            rows[index].toggle = !old
            rows[index].detail = L10n.string(old ? "Off" : "On",table:.common)
            updateVisibleSwitch(at:index)
        },group:group,footer:footer,note:note)
    }
    func webChoice(_ title:String,_ names:[String],_ selected:Int,note:String? = nil,group:String? = nil,footer:String? = nil,_ picked:@escaping (Int)->Void) -> Row {
        let menu = UIMenu(options:.singleSelection,children:names.enumerated().map { index,name in
            UIAction(title:name,state:index == selected ? .on : .off) { _ in if index != selected { TouchFeedback.shared.play(.detent); picked(index) } }
        })
        return Row(title:title,detail:names.indices.contains(selected) ? names[selected] : "",action:{ [weak self] in
            guard let self, let index = rows.firstIndex(where:{ $0.title == title }) else { return }
            (table.cellForRow(at:IndexPath(row:index,section:0)) as? SettingCell)?.openColors()
        },choices:menu,group:group,footer:footer,note:note)
    }

    func browsingSettings() {
        let set = BrowserSettings.load(), modes = BrowserMode.allCases, engines = BrowserEngine.allCases.filter { TorLink.present || !$0.onion }
        func edit(_ change:@escaping (inout BrowserSettings)->Void) { BrowserSettings.edit(change); if BrowserSettings.load().mode == .disabled { BrowserAgent.shared.stop() } }
        func flag(_ title:String,_ path:WritableKeyPath<BrowserSettings,Bool>,note:String? = nil,group:String? = nil,footer:String? = nil) -> Row {
            webFlag(say(title),set[keyPath:path],note:note.map(say),group:group.map { $0.isEmpty ? "" : say($0) },footer:footer) { on in edit { $0[keyPath:path] = on } }
        }
        func sites(_ page:String,_ title:String,_ note:String,_ path:WritableKeyPath<BrowserSettings,[String]>,footer:String? = nil) -> Row {
            Row(title:say(title),action:{ [weak self] in
                self?.webPage("Browsing." + page,say(title),[Row(title:say(title),roomCell:{ HostCell(SiteList(note:say(note),path:path)) })])
            },footer:footer,value:L10n.number(set[keyPath:path].count))
        }
        func inner<V:View>(_ page:String,_ title:String,value:String = "",group:String? = nil,_ view:@escaping ()->V) -> Row {
            Row(title:say(title),action:{ [weak self] in self?.webPage("Browsing." + page,say(title),[Row(title:say(title),roomCell:{ HostCell(view()) })]) },group:group,value:value)
        }
        var items = [webChoice(say("Browsing"),modes.map(Self.name),modes.firstIndex(of:set.mode) ?? 0,footer:Self.about(set.mode)) { [weak self] index in edit { $0.mode = modes[index] }; self?.again { self?.browsingSettings() } }]
        if set.mode != .disabled {
            items.append(webChoice(say("Search engine"),engines.map(\.name),engines.firstIndex(of:set.engine) ?? 0,group:"",
                                   footer:set.engine.onion ? say("This one can only be reached through Tor, so Dot opens every page through Tor.") : say("Dot opens the results page of this engine with your words in its address.")) { [weak self] index in
                edit { $0.engine = engines[index] }; self?.again { self?.browsingSettings() }
            })
            items += [
                { var row = sites("allow","Allowed sites","Dot may work on these without asking when browsing is set to On its own.",\.allow); row.group = say("Sites"); return row }(),
                sites("block","Blocked sites","Dot never opens these, or anything under them.",\.block),
                flag("Only allowed sites",\.onlyAllowed),
                flag("Block ads and trackers",\.shield,group:"Protection"),
                flag("Hide pop-ups and cookie notices",\.calm),
                sites("unshielded","Sites without blocking","Ads and pop-ups load on these. Use it when a page does not work.",\.unshielded),
                Row(title:say("Never opened"),action:{ [weak self] in self?.wallSettings() },footer:Self.lists),
                flag("Private browsing",\.secret,note:"Keeps no history and no cookies",group:"Privacy"),
                flag("Stay signed in",\.keeps,note:"Keeps cookies between answers"),
                flag("Cookies",\.cookies),
                inner("history","History") { SiteHistory() },
                { var row = inner("data","Website data") { SiteData() }; row.footer = say("The browser shares nothing with Safari. Your photos, health, contacts and memories are never put into a search without asking you."); return row }(),
                flag("JavaScript",\.scripts,note:"Many pages stay empty without it",group:"Pages"),
                sites("scripts","Sites without JavaScript","Programs in these pages do not run.",\.scriptless),
                webChoice(say("Downloads"),[say("Never"),say("Ask first"),say("Allow")],BrowserSettings.Downloads.allCases.firstIndex(of:set.downloads) ?? 1) { [weak self] index in edit { $0.downloads = BrowserSettings.Downloads.allCases[index] }; self?.again { self?.browsingSettings() } },
                webFlag(say("Pictures and maps in answers"),UserDefaults.standard.object(forKey:AnswerArt.key) as? Bool ?? true,group:say("Answers"),footer:say("Dot looks up the names of places and things from an answer on Wikipedia and Apple Maps.")) { UserDefaults.standard.set($0,forKey:AnswerArt.key) },
                inner("dots","Each Dot",group:"") { SiteDots() },
                inner("limits","Limits",value:BrowserAgent.say("%lld steps",set.steps)) { SiteLimits() }
            ]
        }
        webPage("Browsing",say("Browsing"),items)
    }
    /// Whose lists these are, and how old.
    private static var lists:String {
        let credit = say("Lists by the EasyList authors, easylist.to, CC BY-SA 3.0, changed into rules for iOS.")
        return Shield.day.map { credit + " " + BrowserAgent.say("From %@.",L10n.date($0,timeStyle:.omitted)) } ?? credit
    }
    /// What Veloxity never connects to. It is built in, so there is nothing to change here.
    private func wallSettings() {
        var items = Wall.shared.names.union(Wall.shared.trees).sorted().map { Row(title:$0,action:nil) }
        items.insert(Row(title:say("Never opened"),roomCell:{ HostCell(Text(say("Pages here are never opened, and nothing inside another page can reach these sites or their networks. Sites with a certificate from a Chinese authority, an invalid one, or none are refused too.")).font(.face(.footnote)).foregroundStyle(SheetKit.soft).padding(.horizontal,18)) }),at:0)
        webPage("Browsing.wall",say("Never opened"),items)
    }
}

private struct SiteList:View {
    let note:String
    let path:WritableKeyPath<BrowserSettings,[String]>
    @State private var sites:[String]
    @State private var text = ""
    @State private var wrong = false
    init(note:String,path:WritableKeyPath<BrowserSettings,[String]>) { self.note = note; self.path = path; _sites = State(initialValue:BrowserSettings.load()[keyPath:path]) }
    var body:some View {
        VStack(spacing:22) {
            Slab(note:wrong ? say("Write a site such as example.org.") : note) {
                HStack(spacing:8) {
                    TextField("example.org",text:$text).font(.face(.body)).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done).onSubmit(add)
                    Button(action:add) { Mark(name:"plus",size:18).frame(width:44,height:44) }.buttonStyle(.borderless).disabled(text.isEmpty).accessibilityLabel(say("Add site"))
                }
                .padding(.leading,18).padding(.trailing,6).frame(minHeight:56)
            }
            if !sites.isEmpty {
                Slab {
                    ForEach(sites,id:\.self) { site in
                        if site != sites.first { PlateLine(inset:18) }
                        PlateRow(title:site) { Button { keep(sites.filter { $0 != site }) } label:{ Mark(name:"xmark",size:15).foregroundStyle(SheetKit.soft).frame(width:44,height:44) }.buttonStyle(.borderless).accessibilityLabel(BrowserAgent.say("Remove %@",site)) }
                    }
                }
            }
        }
    }
    private func keep(_ now:[String]) { withAnimation(.snappy(duration:0.24)) { sites = now }; BrowserSettings.edit { $0[keyPath:path] = now } }
    private func add() {
        guard let site = BrowserSettings.clean(text) else { wrong = true; TouchFeedback.shared.play(.warning); return }
        wrong = false; text = ""
        if !sites.contains(site) { keep([site] + sites) }
    }
}

private struct SiteHistory:View {
    @State private var visits = BrowserVisit.all()
    var body:some View {
        if visits.isEmpty { Text(say("Pages that Dot opens are listed here.")).font(.face(.body)).foregroundStyle(SheetKit.soft).padding(.horizontal,18) }
        else {
            VStack(spacing:22) {
                Slab(note:say("Kept on this device only.")) {
                    LazyVStack(spacing:0) {
                        ForEach(visits) { visit in
                            if visit != visits.first { PlateLine(inset:18) }
                            PlateRow(title:visit.title,detail:(URL(string:visit.url)?.host() ?? visit.url) + ", " + L10n.date(visit.at),action:{ if let url = URL(string:visit.url) { UIApplication.shared.open(url) } })
                        }
                    }
                }
                Slab { PlateRow(icon:"trash",title:say("Clear history"),destructive:true,action:{ BrowserVisit.erase(); visits = [] }) }
            }
        }
    }
}

private struct SiteData:View {
    @State private var records:[WKWebsiteDataRecord]?
    var body:some View {
        VStack(spacing:22) {
            if let records {
                if records.isEmpty { Text(say("No site has left anything here.")).font(.face(.body)).foregroundStyle(SheetKit.soft).padding(.horizontal,18) }
                else {
                    Slab {
                        ForEach(records,id:\.displayName) { record in
                            if record != records.first { PlateLine(inset:18) }
                            PlateRow(title:record.displayName) { Button { Task { await BrowserAgent.kept.removeData(ofTypes:record.dataTypes,for:[record]); await load() } } label:{ Mark(name:"xmark",size:15).foregroundStyle(SheetKit.soft).frame(width:44,height:44) }.buttonStyle(.borderless).accessibilityLabel(BrowserAgent.say("Remove %@",record.displayName)) }
                        }
                    }
                    Slab { PlateRow(icon:"trash",title:say("Clear all website data"),destructive:true,action:{ Task { await BrowserAgent.kept.removeData(ofTypes:WKWebsiteDataStore.allWebsiteDataTypes(),modifiedSince:.distantPast); await load() } }) }
                }
            } else { ProgressView().frame(maxWidth:.infinity).padding(40) }
        }
        .task { await load() }
    }
    private func load() async { records = await BrowserAgent.kept.dataRecords(ofTypes:WKWebsiteDataStore.allWebsiteDataTypes()).sorted { $0.displayName < $1.displayName } }
}

private struct SiteDots:View {
    @State private var set = BrowserSettings.load()
    @State private var dots:[(id:String,name:String)] = [(PersonalSettings.main,say("Your main Dot")),(PersonalSettings.companion,words("Companions"))]
    var body:some View {
        Slab(note:say("A Dot can have less than the general setting, never more.")) {
            ForEach(dots,id:\.id) { dot in
                if dot.id != dots.first?.id { PlateLine(inset:18) }
                PlateRow(title:dot.name) {
                    Choice(dot.name,selection:Binding(get:{ min(set.mode,set.dots[dot.id] ?? .autonomous) },set:{ set.dots[dot.id] = $0 == set.mode ? nil : $0; let now = set.dots; BrowserSettings.edit { $0.dots = now } })) {
                        ForEach(BrowserMode.allCases.filter { $0 <= set.mode },id:\.self) { Text(NativeWorkspace.name($0)).tag($0) }
                    }
                }
            }
        }
        .task {
            guard !HybridRuntime.requiresDevice, let value = try? await ChatAPI().json("dots"), let list = value["dots"] as? [Object] else { return }
            dots += list.compactMap { dot in (dot["id"] as? String).map { ($0,dot["name"] as? String ?? $0) } }
        }
    }
}

private struct SiteLimits:View {
    @State private var steps = Double(BrowserSettings.load().steps)
    @State private var seconds = Double(BrowserSettings.load().seconds)
    var body:some View {
        Slab(note:say("When a limit is reached, Dot answers with what it has read so far.")) {
            VStack(alignment:.leading,spacing:6) {
                HStack { Text(say("Steps for one answer")).font(.face(.body)); Spacer(); Text(L10n.number(Int(steps))).font(.face(.body)).monospacedDigit().foregroundStyle(SheetKit.soft) }
                Slider(value:$steps,in:5...120,step:5).accessibilityLabel(say("Steps for one answer")).accessibilityValue(L10n.number(Int(steps)))
            }.padding(18)
            PlateLine(inset:18)
            VStack(alignment:.leading,spacing:6) {
                HStack { Text(say("Time for one answer")).font(.face(.body)); Spacer(); Text(Duration.seconds(seconds).formatted(.units(allowed:[.minutes,.seconds],width:.abbreviated))).font(.face(.body)).monospacedDigit().foregroundStyle(SheetKit.soft) }
                Slider(value:$seconds,in:60...1200,step:60).accessibilityLabel(say("Time for one answer")).accessibilityValue(Duration.seconds(seconds).formatted(.units(allowed:[.minutes],width:.wide)))
            }.padding(18)
        }
        .onChange(of:steps) { _,now in BrowserSettings.edit { $0.steps = Int(now) } }
        .onChange(of:seconds) { _,now in BrowserSettings.edit { $0.seconds = Int(now) } }
    }
}

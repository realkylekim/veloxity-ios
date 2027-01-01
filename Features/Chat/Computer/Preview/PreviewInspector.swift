import SwiftUI

/// What the page did: what it said, what it fetched, what it is made of and how long it took. Everything here was
/// reported by the page itself, and what it did not report is not shown.
struct PreviewInspector:View {
    @ObservedObject var page:PreviewPage
    @ObservedObject var record:PageRecord
    let close:()->Void, find:()->Void
    enum Part:String,CaseIterable { case console = "Console", network = "Network", element = "Element", speed = "Speed" }
    @AppStorage("preview.inspector") private var part = Part.console
    @State private var typed = ""
    @State private var opened:String?
    @State private var faults:[[String:Any]]?
    private func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.computer) : L10n.filled(key,table:.computer,values) }
    private static let code = Font(UIFont.code(ofSize:12))

    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:8) {
                KitTabs(titles:Part.allCases.map { say($0.rawValue) },chosen:Part.allCases.firstIndex(of:part) ?? 0,pick:{ part = Part.allCases[$0] },full:true,least:64)
                button("trash","Clear") { record.clear() }
                button("xmark","Close",close)
            }.padding(.leading,14).padding(.trailing,4).padding(.top,8).padding(.bottom,4)
            switch part {
            case .console: console
            case .network: network
            case .element: element
            case .speed: speed
            }
        }
        .foregroundStyle(SheetKit.ink).background(SheetKit.plate)
        .onChange(of:page.chosen == nil) { _,none in if !none { part = .element } }
    }
    private func button(_ icon:String,_ name:String,_ act:@escaping ()->Void) -> some View {
        Button(action:act) { Mark(name:icon,size:17).frame(width:44,height:44).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(say(name))
    }
    private func nothing(_ text:String) -> some View { Text(verbatim:say(text)).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.center).padding(28).frame(maxWidth:.infinity) }

    // MARK: Console

    private var console:some View {
        VStack(spacing:0) {
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    ForEach(record.errors) { one in line(one.message,place:one.source.isEmpty ? "" : place(one.source,one.line),stack:one.stack,bad:true,count:1) }
                    ForEach(record.console) { one in line(one.text,place:one.source.isEmpty ? "" : place(one.source,one.line),stack:"",bad:one.level == "error" || one.level == "assert",warns:one.level == "warn",count:one.count) }
                }
            }.defaultScrollAnchor(.bottom).overlay { if record.console.isEmpty, record.errors.isEmpty { nothing("The page has not written anything yet.") } }
            PlateLine(inset:0)
            HStack(spacing:8) {
                Text(verbatim:"›").font(Self.code).foregroundStyle(SheetKit.soft)
                CodeField(hint:say("Run JavaScript on the page"),text:$typed,style:.footnote) { let text = typed; typed = ""; Task { await page.run(text) } }
            }.padding(.horizontal,16).frame(minHeight:46)
        }
    }
    private func place(_ source:String,_ line:Int) -> String { (URL(string:source)?.lastPathComponent ?? source) + (line > 0 ? ":\(line)" : "") }
    private func line(_ text:String,place:String,stack:String,bad:Bool,warns:Bool = false,count:Int) -> some View {
        VStack(alignment:.leading,spacing:3) {
            HStack(alignment:.firstTextBaseline,spacing:8) {
                if bad || warns { Mark(name:bad ? "exclamationmark.circle" : "exclamationmark.triangle",size:13).foregroundStyle(bad ? Color.red : Color.orange) }
                Text(verbatim:text).font(Self.code).foregroundStyle(bad ? Color.red : SheetKit.ink).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                if count > 1 { Text(verbatim:"×\(count)").font(.face(.caption)).foregroundStyle(SheetKit.soft).monospacedDigit() }
            }
            if !stack.isEmpty { Text(verbatim:stack).font(Font(UIFont.code(ofSize:10.5))).foregroundStyle(SheetKit.soft).lineLimit(6) }
            if !place.isEmpty { Text(verbatim:place).font(.face(.caption)).foregroundStyle(SheetKit.soft) }
        }.padding(.horizontal,16).padding(.vertical,8).background(bad ? Color.red.opacity(0.07) : .clear).overlay(alignment:.bottom) { PlateLine() }
    }

    // MARK: Network

    private var network:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:0) {
                ForEach(record.connections) { one in
                    HStack(spacing:10) {
                        Circle().fill(one.state == "open" ? Color.green : SheetKit.soft).frame(width:7,height:7)
                        VStack(alignment:.leading,spacing:2) { Text(verbatim:path(one.url)).font(Self.code).lineLimit(1).truncationMode(.middle); Text(verbatim:one.kind == "websocket" ? "WebSocket" : "EventSource").font(.face(.caption)).foregroundStyle(SheetKit.soft) }
                        Spacer(minLength:0)
                        Text(verbatim:"↑\(one.sent) ↓\(one.received)").font(.face(.caption)).monospacedDigit().foregroundStyle(SheetKit.soft)
                    }.padding(.horizontal,16).padding(.vertical,9).overlay(alignment:.bottom) { PlateLine() }.accessibilityElement(children:.combine)
                }
                ForEach(record.requests) { one in request(one) }
                if record.requests.isEmpty, record.connections.isEmpty { nothing("The page has not fetched anything yet.") }
            }
        }
    }
    private func path(_ text:String) -> String { guard let url = URL(string:text) else { return text }; let rest = url.path() + (url.query().map { "?" + $0 } ?? ""); return PreviewPage.local(url.host()) && url.port == page.port ? rest : (url.host() ?? "") + rest }
    private func request(_ one:PageRecord.Request) -> some View {
        let bad = one.status >= 400 || !one.failed.isEmpty, on = opened == one.id
        return Button { TouchFeedback.shared.play(.detent); withAnimation(.easeOut(duration:0.16)) { opened = on ? nil : one.id } } label:{
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:10) {
                    // Nothing is said about an answer whose number the page may not see.
                    Text(verbatim:one.failed.isEmpty ? one.status == 0 ? "–" : "\(one.status)" : "✕").font(.face(.subheadline)).monospacedDigit().foregroundStyle(bad ? Color.red : SheetKit.soft).frame(width:34,alignment:.leading)
                    Text(verbatim:(one.method == "GET" ? "" : one.method + " ") + path(one.url)).font(Self.code).foregroundStyle(bad ? Color.red : SheetKit.ink).lineLimit(on ? 4 : 1).truncationMode(.middle).frame(maxWidth:.infinity,alignment:.leading)
                    Text(verbatim:"\(Int(one.duration)) ms").font(.face(.caption)).monospacedDigit().foregroundStyle(SheetKit.soft)
                }
                if on {
                    if !one.failed.isEmpty { Text(verbatim:one.failed).font(.face(.footnote)).foregroundStyle(Color.red) }
                    ForEach(one.headers.keys.sorted(),id:\.self) { key in Text(verbatim:key + ": " + (one.headers[key] ?? "")).font(Font(UIFont.code(ofSize:11))).foregroundStyle(SheetKit.soft).textSelection(.enabled) }
                    if one.received > 0 { Text(verbatim:FileTools.size(Int64(one.received))).font(.face(.caption)).foregroundStyle(SheetKit.soft) }
                    if !one.body.isEmpty { Text(verbatim:one.body).font(Font(UIFont.code(ofSize:11))).lineLimit(24).textSelection(.enabled) }
                }
            }.multilineTextAlignment(.leading).padding(.horizontal,16).padding(.vertical,9).frame(minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain).overlay(alignment:.bottom) { PlateLine() }
    }

    // MARK: Element

    private var element:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                Button { TouchFeedback.shared.play(.detent); find() } label:{ HStack(spacing:10) { Mark(name:"scope",size:18); Text(verbatim:say(page.chosen == nil ? "Choose an element on the page" : "Choose another")).font(.face(.body)) }.frame(maxWidth:.infinity,minHeight:46).background(SheetKit.ink.opacity(0.07),in:RoundedRectangle(cornerRadius:14,style:.continuous)) }.buttonStyle(.plain)
                if let one = page.chosen { ElementFacts(facts:one) }
                Button { Task { faults = (try? await page.ask(PageScript.check)) as? [[String:Any]] ?? [] } } label:{ HStack(spacing:10) { Mark(name:"checkmark.shield",size:18); Text(verbatim:say("Check the layout")).font(.face(.body)) }.frame(maxWidth:.infinity,minHeight:46).background(SheetKit.ink.opacity(0.07),in:RoundedRectangle(cornerRadius:14,style:.continuous)) }.buttonStyle(.plain)
                if let faults {
                    if faults.isEmpty { Text(verbatim:say("No layout faults were found at this size.")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft) }
                    ForEach(faults.indices,id:\.self) { n in
                        Button { Task { await page.choose(faults[n]["ref"]) } } label:{ VStack(alignment:.leading,spacing:2) { Text(verbatim:say(PreviewFaults.titles[faults[n]["kind"] as? String ?? ""] ?? "Fault")).font(.face(.subheadline)); Text(verbatim:PreviewFaults.detail(faults[n])).font(Font(UIFont.code(ofSize:11))).foregroundStyle(SheetKit.soft).lineLimit(3) }.multilineTextAlignment(.leading).frame(maxWidth:.infinity,minHeight:44,alignment:.leading) }.buttonStyle(.plain)
                    }
                }
            }.padding(16)
        }
    }

    // MARK: Speed

    private var speed:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:0) {
                let load = record.load
                let rows:[(String,String?)] = [("First answer",ms(load.ttfb)),("First content",ms(load.firstContentfulPaint)),("Largest content",ms(load.largestContentfulPaint)),("Structure ready",ms(load.domReady)),("Loaded",ms(load.load)),("Movement of the layout",load.layoutShift.map { String(format:"%.3f",$0) }),("Files",load.resources > 0 ? "\(load.resources)" : nil),("Transferred",load.transferred > 0 ? FileTools.size(Int64(load.transferred)) : nil)]
                let known = rows.filter { $0.1 != nil }
                if known.isEmpty { nothing("There is nothing to measure yet. Reload the page.") }
                ForEach(known,id:\.0) { name,value in
                    HStack { Text(verbatim:say(name)).font(.face(.body)); Spacer(); Text(verbatim:value ?? "").font(.face(.body)).monospacedDigit().foregroundStyle(SheetKit.soft) }.padding(.horizontal,16).frame(minHeight:46).overlay(alignment:.bottom) { PlateLine() }.accessibilityElement(children:.combine)
                }
                if !known.isEmpty { Text(verbatim:say("Linux on this device is emulated, so its servers answer more slowly than they would elsewhere.")).font(.face(.footnote)).foregroundStyle(SheetKit.soft).padding(16) }
            }
        }
    }
    private func ms(_ value:Double?) -> String? { value.map { $0 < 1000 ? "\(Int($0)) ms" : String(format:"%.1f s",$0 / 1000) } }
}

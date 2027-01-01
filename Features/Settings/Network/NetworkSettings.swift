import SwiftUI
import UIKit

private func say(_ key:String) -> String { BrowserAgent.say(key) }

/// Settings, Network. Tor, the bridges it may use, and the proxy in front of it.
extension NativeWorkspace {
    private static var torState:String {
        switch TorLink.shared.phase {
        case .off: say("Not connected")
        case .connecting(let part): BrowserAgent.say("Connecting, %@",L10n.percent(Double(part) / 100))
        case .ready: say("Connected")
        case .failed: say("Could not connect. If this network blocks Tor, choose a bridge below.")
        }
    }
    static func name(_ bridges:TorSettings.Bridges) -> String {
        switch bridges { case .none: say("No bridge"); case .obfs4: "obfs4"; case .snowflake: "Snowflake"; case .meek: "meek"; case .custom: say("Your own bridges") }
    }
    private static func about(_ bridges:TorSettings.Bridges) -> String {
        let key = switch bridges {
        case .none: "A bridge is a way into Tor that is not on the public list. Use one where Tor is blocked."
        case .obfs4: "Makes the connection look like random data. A good first choice."
        case .snowflake: "Goes through the browsers of volunteers. It looks like a video call."
        case .meek: "Looks like a visit to a large website. Slow, for when nothing else works."
        case .custom: "Paste the lines you got from the Tor Project or from someone you trust."
        }
        return say(key)
    }
    private static func name(_ kind:TorSettings.Proxy.Kind) -> String { switch kind { case .off: say("Off"); case .https: "HTTP"; case .socks4: "SOCKS4"; case .socks5: "SOCKS5" } }

    /// The limits of StarMesh, the same ones as in its own room.
    func meshSettings() { webPage("StarMesh","StarMesh",[Row(title:"StarMesh",roomCell:{ HostCell(VStack(alignment:.leading,spacing:22) { MeshRules() }) })]) }

    func networkSettings() {
        let browser = BrowserSettings.load(), tor = TorSettings.load(), kinds = TorSettings.Bridges.allCases, proxies = TorSettings.Proxy.Kind.allCases
        func change(_ edit:(inout TorSettings)->Void) { var now = TorSettings.load(); edit(&now); now.save(); TorLink.shared.renew() }
        func refresh() { let place = table.contentOffset; networkSettings(); table.layoutIfNeeded(); table.setContentOffset(place,animated:false) }
        var items = [
            webFlag(say("Use Tor"),browser.throughTor,note:browser.throughTor ? Self.torState : nil,group:"Tor",footer:say("Tor hides your address from the sites Dot opens. Pages load more slowly, and some sites turn Tor away. Maps still come straight from Apple.")) { on in
                BrowserSettings.edit { $0.tor = on; if !on, $0.engine.onion { $0.engine = .duckduckgo } }
                if !on { TorLink.shared.rest() }
                refresh()
            }
        ]
        if browser.throughTor, TorLink.shared.phase == .off || TorLink.shared.phase == .failed {
            items[0].footer = nil
            items.append(Row(title:say("Connect now"),action:{ Task { try? await TorLink.shared.connect() } },footer:say("Tor hides your address from the sites Dot opens. Pages load more slowly, and some sites turn Tor away. Maps still come straight from Apple.")))
        }
        items.append(webChoice(say("Bridge"),kinds.map(Self.name),kinds.firstIndex(of:tor.bridges) ?? 0,group:say("Bridges"),footer:Self.about(tor.bridges)) { index in change { $0.bridges = kinds[index] }; refresh() })
        if tor.bridges == .custom {
            items.append(Row(title:say("Your own bridges"),roomCell:{ HostCell(BridgeLines()) }))
        } else if tor.bridges != .none {
            items[items.count - 1].footer = nil
            items.append(Row(title:say("Get the latest bridges"),action:{ [weak self] in
                guard let self else { return }
                status.text = nil
                run { [weak self] in
                    do { let fresh = try await TorSettings.refresh(); change { $0.fresh = fresh }; TouchFeedback.shared.play(.success); refresh(); self?.status.text = say("The bridges are up to date.") }
                    catch { self?.status.text = say("The Tor Project could not be reached. The bridges on this device stay in use.") }
                }
            },footer:Self.about(tor.bridges) + " " + say("Asks bridges.torproject.org.")))
        }
        items.append(webChoice(say("Proxy in front of Tor"),proxies.map(Self.name),proxies.firstIndex(of:tor.proxy.kind) ?? 0,group:say("Proxy"),footer:say(tor.proxy.kind != .off && tor.chosen.contains { $0.transport == "snowflake" } ? "Snowflake cannot use a proxy. Choose another bridge, or turn the proxy off." : "For networks that only let connections out through a proxy. Tor and its bridges go through it.")) { index in change { $0.proxy.kind = proxies[index] }; refresh() })
        if tor.proxy.kind != .off { items.append(Row(title:say("Proxy"),roomCell:{ HostCell(ProxyForm()) })) }
        webPage("Network",say("Network"),items)
        // The first row says what Tor is really doing.
        requestTask = Task { [weak self] in
            var last = TorLink.shared.phase
            for await phase in TorLink.shared.$phase.values {
                guard let self, !Task.isCancelled, settingsPage == "Network" else { return }
                guard phase != last else { continue }
                let shape = { (p:TorLink.Phase) in p == .off || p == .failed }
                if shape(phase) != shape(last) { last = phase; refresh(); return }
                last = phase
                rows[0].note = Self.torState
                table.reconfigureRows(at:[IndexPath(row:0,section:0)])
            }
        }
    }
}

private struct BridgeLines:View {
    @State private var text = TorSettings.load().lines
    @FocusState private var writing:Bool
    var body:some View {
        let read = TorSettings.read(text)
        Slab(note:read.bad.isEmpty ? (read.good.isEmpty ? say("One bridge on each line: obfs4, webtunnel, snowflake, meek_lite, or just an address and a fingerprint.") : BrowserAgent.say("%lld bridges ready",read.good.count))
             : BrowserAgent.say("This line is not a bridge: %@",String(read.bad[0].prefix(60)))) {
            TextField("obfs4 192.0.2.1:443 …",text:$text,axis:.vertical).font(.system(.footnote,design:.monospaced)).lineLimit(4...14)
                .textInputAutocapitalization(.never).autocorrectionDisabled().focused($writing).padding(18)
            PlateLine(inset:18)
            HStack {
                PasteButton(payloadType:String.self) { found in text = ([text] + found).filter { !$0.isEmpty }.joined(separator:"\n"); keep() }.labelStyle(.titleOnly).buttonBorderShape(.capsule)
                Spacer()
                if writing { Button(L10n.string("Done",table:.common)) { writing = false }.buttonStyle(.borderless).font(.face(.body,.semibold)) }
            }.padding(.horizontal,18).padding(.vertical,10)
        }
        .onChange(of:writing) { _,on in if !on { keep() } }
        .onDisappear(perform:keep)
    }
    private func keep() {
        var now = TorSettings.load()
        guard now.lines != text else { return }
        now.lines = text; now.save(); TorLink.shared.renew()
    }
}
private struct ProxyForm:View {
    @State private var proxy = TorSettings.load().proxy
    @State private var port = String(TorSettings.load().proxy.port)
    @State private var word = TorSettings.word
    @FocusState private var place:Int?
    var body:some View {
        Slab(note:proxy.host.isEmpty || proxy.ready ? "" : say("The port is a number from 1 to 65535.")) {
            line(say("Address")) { TextField("192.0.2.1",text:$proxy.host).keyboardType(.URL).focused($place,equals:0) }
            PlateLine(inset:18)
            line(say("Port")) { TextField("1080",text:$port).keyboardType(.numberPad).focused($place,equals:1) }
            PlateLine(inset:18)
            line(say("User name")) { TextField(say("Optional"),text:$proxy.user).focused($place,equals:2) }
            if proxy.kind != .socks4 {
                PlateLine(inset:18)
                line(say("Password")) { SecureField(say("Optional"),text:$word).textContentType(nil).focused($place,equals:3) }
            }
        }
        .onChange(of:port) { _,now in proxy.port = Int(now) ?? 0 }
        .onChange(of:place) { _,now in if now == nil { keep() } }
        .onDisappear(perform:keep)
    }
    private func line<V:View>(_ title:String,_ field:()->V) -> some View {
        HStack(spacing:12) {
            Text(title).font(.face(.body)).frame(maxWidth:.infinity,alignment:.leading)
            field().font(.face(.body)).multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done).accessibilityLabel(title)
        }.padding(.horizontal,18).frame(minHeight:56)
    }
    private func keep() {
        var now = TorSettings.load(), next = proxy
        next.host = next.host.trimmingCharacters(in:.whitespaces); next.kind = now.proxy.kind
        guard now.proxy != next || TorSettings.word != word else { return }
        now.proxy = next; now.save(); TorSettings.word = word; TorLink.shared.renew()
    }
}

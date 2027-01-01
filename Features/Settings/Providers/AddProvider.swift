import SwiftUI
import UniformTypeIdentifiers

/// What is needed to try a service and keep it. The key goes to the address the person sees and to no other.
@MainActor enum AIConnect {
    /// Keeps it only when it answers. A service without a list of models is kept and asks for a name.
    static func join(_ provider:AIProvider,_ secret:AISecret?) async throws -> UUID {
        let engine = try AIHub.shared.engine()
        if let same = engine.registry.snapshot.value.providers.first(where:{ $0.base == provider.base && $0.service == provider.service && $0.id != provider.id }), same.base.isEmpty == false, let secret {
            // The same place again: one more account there, not a second provider.
            var checked = provider; checked.id = UUID()
            try await check(engine,checked,secret)
            try engine.registry.keys.vault.update(same.id) { $0.append(secret) }
            return same.id
        }
        // Two services on one computer are told apart by their ports.
        var one = provider
        if engine.registry.snapshot.value.providers.contains(where:{ $0.name == one.name }), let url = URL(string:one.base), one.name == url.host(), let port = url.port { one.name += ":\(port)" }
        try await check(engine,one,secret)
        return provider.id
    }
    private static func check(_ engine:AIEngine,_ p:AIProvider,_ secret:AISecret?) async throws {
        let line = AILine(provider:p,secret:secret ?? AISecret(),transport:AIHub.transport)
        var list:[AIModel] = []
        do { list = try await AIAdapters.of(p.dialect).models(line) } catch let fault as AIFault where [.unsupported,.missing].contains(fault.kind) && fault.status == nil {}
        guard engine.registry.snapshot.value.provider(p.id) == nil else { return }
        var p = p
        // Two services on one machine: the port tells them apart.
        if engine.registry.snapshot.value.providers.contains(where:{ $0.name == p.name }), let port = URL(string:p.base)?.port { p.name += ":\(port)" }
        if engine.registry.snapshot.value.providers.contains(where:{ $0.base == p.base && $0.service == p.service }), secret != nil { return }
        try await AIHub.shared.keep(p,keys:secret.map { [$0] } ?? [])
        try await engine.registry.listed(list,for:p,at:Date())
    }
}

struct AddProvider:View {
    let done:(UUID)->Void
    @Environment(\.roomGo) private var go
    @State private var pasted = ""
    @State private var key = ""
    @State private var plan:AIProbe.Plan?
    @State private var seen:AIProbe.Report?
    @State private var working = false
    @State private var importing = false
    private var store:ProviderStore { .shared }
    var body:some View {
        RoomPage(aiText("Add a provider")) {
            Plate(note:aiText("An address, a cURL command, an OpenAPI description or a saved profile. The kind of service is found out for you.")) {
                RoomField(title:aiText("Paste anything you have"),hint:"https://",text:$pasted,tall:true,code:pasted.count > 60,least:1)
                if plan != nil || seen != nil {
                    PlateLine()
                    RoomField(title:aiText("Key, if it needs one"),text:$key,secret:true)
                }
            }
            .onChange(of:pasted) { _,_ in seen = nil; plan = address }
            .onChange(of:key) { _,_ in seen = nil }
            if !pasted.isEmpty { found }
            if pasted.isEmpty {
                section(aiText("Services"),AICatalogue.all.filter { !$0.local && $0.id != "github" && $0.id != "other" })
                section(aiText("On your own machines"),AICatalogue.all.filter(\.local))
                Plate {
                    RoomRow("slider.horizontal.3",aiText("Describe one yourself"),detail:aiText("For a service that is not listed")) { go(.builder(nil)) }
                    PlateLine(inset:54)
                    RoomRow("square.and.arrow.down",aiText("Open a file"),detail:aiText("A profile or an OpenAPI description")) { importing = true }
                }
            }
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.json,.yaml,.plainText,.data]) { result in
            store.act {
                let url = try result.get(), open = url.startAccessingSecurityScopedResource()
                defer { if open { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf:url)
                guard data.count <= 8 << 20 else { throw AIFault(.tooLong,"") }
                pasted = String(decoding:data,as:UTF8.self)
            }
        }
    }
    /// An address by itself can be asked what it is.
    private var address:AIProbe.Plan? {
        let text = pasted.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.contains(where:\.isWhitespace), !text.hasPrefix("{"), text.contains(".") || text.contains(":") else { return nil }
        return try? probe.plan(text)
    }
    private var probe:AIProbe {
        var secret:AISecret?; if !key.isEmpty { secret = AISecret(); secret?.key = key }
        var net = AINetwork(); net.plain = AIReach(pasted.contains("://") ? pasted : "http://" + pasted) != .internet
        return AIProbe(transport:AIHub.transport,credential:secret,network:net)
    }
    @ViewBuilder private var found:some View {
        if let plan {
            VStack(alignment:.leading,spacing:10) {
                if let seen {
                    if let p = seen.provider {
                        Plate(title:aiText("Found"),note:p.reach == .internet && p.auth != .none ? aiText("Your key is sent to %@ and nowhere else.",plan.host) : nil) {
                            HStack(spacing:14) {
                                BrandMark(p,size:34)
                                VStack(alignment:.leading,spacing:3) { Text(p.name).font(.face(.headline)); Text(aiText("%@ models",L10n.number(seen.models.count))).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }
                                Spacer()
                            }.padding(16)
                        }
                        RoomButton(title:aiText("Connect"),busy:working) { connect(p) }
                    } else if seen.needsKey == true, key.isEmpty {
                        Text(aiText("It answers, but wants a key. Enter it above and look again.")).font(.face(.callout)).padding(.horizontal,16)
                        RoomButton(title:aiText("Look again"),busy:working) { look() }
                    } else {
                        Text(aiText("Nothing that is known answered there. Check the address, or describe the service yourself.")).font(.face(.callout)).padding(.horizontal,16)
                        RoomButton(title:aiText("Describe it"),quiet:true) { go(.builder(nil)) }
                    }
                } else {
                    Text(plan.keyedHost(key) ? aiText("This asks %@ which kind of service it is. Your key is sent there and nowhere else.",plan.host) : aiText("This asks %@ which kind of service it is.",plan.host)).font(.face(.callout)).foregroundStyle(SheetKit.soft).padding(.horizontal,16)
                    RoomButton(title:aiText("Find out"),busy:working) { look() }
                }
            }
        } else if pasted.count > 6 { RoomButton(title:aiText("Read it"),busy:working) { read() } }
    }
    private func look() {
        working = true
        store.act {
            defer { working = false }
            let probe = probe, plan = try probe.plan(pasted)
            seen = try await probe.run(plan,confirmedHost:plan.host)
        }
    }
    private func connect(_ p:AIProvider) {
        working = true
        store.act {
            defer { working = false }
            var secret:AISecret?; if !key.isEmpty { secret = AISecret(); secret?.key = key }
            let id = try await AIConnect.join(p,secret)
            TouchFeedback.shared.play(.success); done(id)
        }
    }
    /// A command or a description is taken apart into the builder. Nothing is sent before it was looked at.
    private func read() {
        store.act {
            let text = pasted.trimmingCharacters(in:.whitespacesAndNewlines)
            if text.lowercased().hasPrefix("curl") {
                let curl = try AICurl.parse(text)
                BuilderDraft.waiting = .init(provider:curl.provider,key:curl.secret,missing:curl.variables)
            } else if let profile = try? AIProfile.parse(Data(text.utf8)) {
                BuilderDraft.waiting = .init(provider:profile.provider,key:nil,missing:profile.omitted)
            } else { BuilderDraft.waiting = .init(provider:try AIOpenAPI.parse(text),key:nil,missing:[]) }
            go(.builder(nil))
        }
    }
    private func section(_ title:String,_ entries:[AIServiceEntry]) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Text(title).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).padding(.leading,16).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns:[GridItem(.adaptive(minimum:148),spacing:10)],spacing:10) {
                ForEach(entries) { entry in
                    Button { go(.service(entry.id)) } label:{
                        HStack(spacing:11) {
                            BrandMark(service:entry.id,size:24)
                            Text(entry.name).font(.face(.callout,.medium)).lineLimit(2).minimumScaleFactor(0.85).multilineTextAlignment(.leading)
                            Spacer(minLength:0)
                        }.padding(.horizontal,14).frame(minHeight:58).background(SheetKit.plate,in:.rect(cornerRadius:19,style:.continuous)).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}
private extension AIProbe.Plan { func keyedHost(_ key:String) -> Bool { !key.isEmpty && !credentialRequests.isEmpty } }

/// One known service: only what it really needs is asked for.
struct ConnectService:View {
    let entry:AIServiceEntry?
    let done:(UUID)->Void
    @State private var address = ""
    @State private var places:[String:String] = [:]
    @State private var key = ""
    @State private var user = ""
    @State private var extra = ""
    @State private var working = false
    @State private var importing = false
    @Environment(\.openURL) private var openURL
    private var store:ProviderStore { .shared }
    var body:some View {
        RoomPage(entry?.name ?? "") {
            if let entry {
                BrandMark(service:entry.id,size:58).frame(maxWidth:.infinity).padding(.vertical,10)
                Plate(note:note(entry)) {
                    if entry.local {
                        RoomField(title:aiText("Address"),hint:entry.base,text:$address)
                        PlateLine()
                        RoomField(title:aiText("Key, if it needs one"),text:$key,secret:true)
                    } else {
                        ForEach(needed(entry),id:\.self) { name in
                            RoomField(title:label(name),hint:name == "region" ? "us-east-1" : "",text:Binding(get:{ places[name] ?? "" },set:{ places[name] = $0.trimmingCharacters(in:.whitespaces) })); PlateLine()
                        }
                        switch entry.auth {
                        case .aws:
                            RoomField(title:aiText("Access key ID"),text:$user); PlateLine()
                            RoomField(title:aiText("Secret access key"),text:$key,secret:true); PlateLine()
                            RoomField(title:aiText("Session token, if you have one"),text:$extra,secret:true)
                        case .google:
                            RoomRow("doc.badge.plus",aiText("Service account file"),value:key.isEmpty ? "" : aiText("Added")) { importing = true }
                        default: RoomField(title:aiText("API key"),text:$key,secret:true)
                        }
                    }
                }
                RoomButton(title:aiText("Connect"),busy:working) { connect(entry) }.disabled(!ready(entry)).opacity(ready(entry) ? 1 : 0.45)
                if let page = entry.keyPage { RoomButton(title:aiText("Get a key"),quiet:true) { openURL(page) } }
            }
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.json]) { result in
            store.act {
                let url = try result.get(), open = url.startAccessingSecurityScopedResource()
                defer { if open { url.stopAccessingSecurityScopedResource() } }
                key = String(decoding:try Data(contentsOf:url).prefix(65536),as:UTF8.self)
            }
        }
        .onAppear { if entry?.local == true, address.isEmpty { address = entry?.base ?? "" } }
    }
    private func needed(_ e:AIServiceEntry) -> [String] { ["resource","account","project","region"].filter { e.base.contains("{\($0)}") } }
    private func label(_ name:String) -> String { switch name { case "resource": aiText("Resource name"); case "account": aiText("Account ID"); case "project": aiText("Project ID"); default: aiText("Region") } }
    private func ready(_ e:AIServiceEntry) -> Bool { e.local ? !address.isEmpty : !key.isEmpty && needed(e).allSatisfy { places[$0]?.isEmpty == false } && (e.auth != .aws || !user.isEmpty) }
    private func note(_ e:AIServiceEntry) -> String {
        if e.local { return aiText("Use the address of the computer it runs on, such as 192.168.1.20. This device calls itself localhost.") }
        let host = URL(string:e.base.replacingOccurrences(of:"{",with:"").replacingOccurrences(of:"}",with:""))?.host() ?? e.name
        return aiText("The key is kept in this device’s Keychain and sent only to %@.",needed(e).isEmpty ? host : e.name)
    }
    private func connect(_ e:AIServiceEntry) {
        working = true
        store.act {
            defer { working = false }
            var p = try e.provider(places:places), secret:AISecret?
            if e.local {
                var text = address.trimmingCharacters(in:.whitespacesAndNewlines)
                if !text.contains("://") { text = "http://" + text }
                guard var c = URLComponents(string:text), c.host != nil else { throw AIFault(.setup,"") }
                if c.port == nil, c.scheme == "http" { c.port = e.port }
                if c.path.isEmpty || c.path == "/" { c.path = URLComponents(string:e.base)?.path ?? "" }
                p.base = c.string ?? text; p.network.plain = c.scheme == "http"
                if !key.isEmpty { p.auth = .bearer }
            }
            if !key.isEmpty { var s = AISecret(); s.key = key.trimmingCharacters(in:.whitespacesAndNewlines); s.user = user.trimmingCharacters(in:.whitespaces); s.extra = extra.trimmingCharacters(in:.whitespaces); secret = s }
            let id = try await AIConnect.join(p,secret)
            TouchFeedback.shared.play(.success); done(id)
        }
    }
}

/// Servers that make themselves known in this network, and addresses the person names.
struct NearbyPage:View {
    let done:(UUID)->Void
    @State private var found:[AINearby] = []
    @State private var address = ""
    @State private var key = ""
    @State private var asked:AINearby?
    @State private var looking = true
    @State private var working:AINearby?
    private var store:ProviderStore { .shared }
    var body:some View {
        RoomPage(aiText("On your network")) {
            VStack(spacing:10) {
                if looking { ProgressView().controlSize(.large) }
                Text(found.isEmpty ? aiText("Looking for Ollama, LM Studio and other servers that make themselves known.") : aiText("Only servers that make themselves known appear here.")).font(.face(.callout)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.center)
            }.frame(maxWidth:.infinity).padding(.vertical,12)
            if !found.isEmpty {
                Plate {
                    ForEach(found,id:\.self) { one in
                        if one != found.first { PlateLine(inset:54) }
                        RoomRow(title:one.name,detail:line(one),value:working == one ? aiText("Connecting…") : "",action:{ if one.needsKey == true { asked = one } else { join(one,nil) } }) { BrandMark(service:AICatalogue.entry(one.kind)?.id ?? "other") }.opacity(one.lost ? 0.45 : 1)
                    }
                }
            }
            Plate(note:aiText("The usual ports of this one computer are tried. No other device is asked.")) {
                RoomField(title:aiText("Name or address of a computer"),hint:"192.168.1.20",text:$address)
            }
            if !address.isEmpty { RoomButton(title:aiText("Look there"),quiet:true) { look() } }
            Text(aiText("Devices in your StarMesh can lend their model too. Turn that on in StarMesh.")).font(.face(.footnote)).foregroundStyle(SheetKit.soft).padding(.horizontal,16)
        }
        .task {
            for await one in AIDiscovery(transport:AIHub.transport).browse() { add(one) }
        }
        .task { try? await Task.sleep(for:.seconds(12)); looking = false }
        .alert(aiText("Key for %@",asked?.name ?? ""),isPresented:Binding(get:{ asked != nil },set:{ if !$0 { asked = nil } })) {
            SecureField(aiText("API key"),text:$key)
            Button(L10n.string("Cancel",table:.common),role:.cancel) { key = "" }
            Button(aiText("Connect")) { if let asked { join(asked,key) }; key = "" }
        } message:{ Text(aiText("Your key is sent to %@ and nowhere else.",asked?.host ?? "")) }
    }
    private func add(_ one:AINearby) {
        withAnimation(.snappy(duration:0.26)) {
            if let i = found.firstIndex(where:{ $0.host == one.host && $0.port == one.port }) { if one.lost { found.remove(at:i) } else { found[i] = one } } else if !one.lost { found.append(one) }
        }
    }
    private func line(_ one:AINearby) -> String {
        var parts = [one.host + ":" + String(one.port)]
        if let n = one.models { parts.append(aiText("%@ models",L10n.number(n))) }
        if let load = one.load { parts.append(aiText("%@ busy",L10n.percent(min(1,max(0,load))))) }
        if one.needsKey == true { parts.append(aiText("Needs a key")) }
        return parts.joined(separator:"\n")
    }
    private func look() {
        looking = true
        store.act { defer { looking = false }; for await one in try AIDiscovery(transport:AIHub.transport).authorised([address.trimmingCharacters(in:.whitespaces)]) { add(one) } }
    }
    private func join(_ one:AINearby,_ key:String?) {
        working = one
        store.act {
            defer { working = nil }
            var net = AINetwork(); net.plain = true
            var secret:AISecret?; if let key, !key.isEmpty { secret = AISecret(); secret?.key = key }
            let probe = AIProbe(transport:AIHub.transport,credential:secret,network:net), plan = try probe.plan("http://\(one.host):\(one.port)")
            guard var p = try await probe.run(plan,confirmedHost:plan.host).provider else { throw AIFault(.unreadable,"") }
            p.name = one.name; done(try await AIConnect.join(p,secret))
        }
    }
}

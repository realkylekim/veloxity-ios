import SwiftUI

/// Something that was read from a command or a file and waits to be looked at.
struct BuilderDraft { var provider:AIProvider, key:AISecret?, missing:[String]; @MainActor static var waiting:BuilderDraft? }

/// Describes how a service is spoken to: by filling in a form, or as JSON. Both show the same thing.
struct ProviderBuilder:View {
    let id:UUID?, done:(UUID)->Void
    @State private var p = AIProvider()
    @State private var secret = AISecret()
    @State private var missing:[String] = []
    @State private var json = false
    @State private var source = ""
    @State private var ready = false
    @State private var working = false
    @State private var shown = ""
    @State private var sample = ""
    @State private var trial = ""
    @State private var steps:[AIFinding] = []
    @State private var icons = false
    private var store:ProviderStore { .shared }
    var body:some View {
        RoomPage(id == nil ? aiText("Describe a service") : aiText("Advanced")) {
            TabsRow(titles:[aiText("Form"),"JSON"],index:Binding(get:{ json ? 1 : 0 },set:{ turn($0 == 1) }))
            if !missing.isEmpty { Text(aiText("Left out, because it looked secret or was not filled in: %@",missing.joined(separator:", "))).font(.face(.callout)).foregroundStyle(SheetKit.soft).padding(.horizontal,16) }
            if json {
                Plate(note:aiText("Keys never appear here. They stay in the Keychain.")) { RoomField(title:aiText("Provider"),text:$source,tall:true,code:true) }
            } else { form }
            trials
            RoomButton(title:id == nil ? aiText("Connect") : aiText("Save"),busy:working,action:save).disabled(p.base.isEmpty && !json).opacity(p.base.isEmpty && !json ? 0.45 : 1)
        }
        .onAppear(perform:start)
        .sheet(isPresented:$icons) { IconPick(chosen:p.icon) { p.icon = $0; icons = false } close:{ icons = false } }
    }

    // MARK: The form

    @ViewBuilder private var form:some View {
        Plate {
            HStack(spacing:0) {
                Button { icons = true } label:{ BrandMark(p,size:30).frame(width:62,height:62) }.accessibilityLabel(aiText("Choose an icon"))
                RoomField(title:aiText("Name"),text:$p.name)
            }
            PlateLine()
            RoomField(title:aiText("Address"),hint:"https://api.example.com/v1",text:$p.base)
            if p.reach != .internet, p.base.hasPrefix("http://") { PlateLine(); toggle(aiText("Allow without encryption"),aiText("Only for this device and your own network"),$p.network.plain) }
        }
        Plate {
            PlateRow(title:aiText("Language it speaks")) { Choice(aiText("Language it speaks"),selection:dialect) { ForEach(AIDialect.allCases,id:\.self) { Text($0.title).tag($0) } } }
        }
        Plate(title:aiText("How to sign in")) {
            PlateRow(title:aiText("Kind")) { Choice(aiText("Kind"),selection:sign) { ForEach(Sign.allCases,id:\.self) { Text($0.title).tag($0) } } }
            switch p.auth {
            case .header(let name,let prefix):
                PlateLine(); RoomField(title:aiText("Header"),hint:"X-API-Key",text:Binding(get:{ name },set:{ p.auth = .header(name:$0,prefix:prefix) }),code:true)
                PlateLine(); RoomField(title:aiText("In front of the key"),text:Binding(get:{ prefix },set:{ p.auth = .header(name:name,prefix:$0) }),code:true)
            case .query(let name): PlateLine(); RoomField(title:aiText("Name in the address"),hint:"key",text:Binding(get:{ name },set:{ p.auth = .query(name:$0) }),code:true)
            case .oauth(let config): oauth(config)
            default: EmptyView()
            }
            if id == nil, p.auth != .none, sign.wrappedValue != .oauth {
                if [.basic,.aws].contains(p.auth) { PlateLine(); RoomField(title:aiText(p.auth == .aws ? "Access key ID" : "User name"),text:$secret.user) }
                PlateLine(); RoomField(title:aiText(p.auth == .basic ? "Password" : "API key"),text:$secret.key,secret:true)
            }
        }
        Pairs(title:aiText("Headers"),note:aiText("Not for secrets. A secret header belongs to the sign-in."),pairs:$p.headers)
        Pairs(title:aiText("Added to the address"),note:nil,pairs:$p.query)
        Plate(title:aiText("Added to every question"),note:aiText("JSON, such as a temperature.")) { JSONField(title:aiText("Body"),value:$p.extra) }
        if p.dialect == .custom { custom }
        Plate(title:aiText("Connection")) {
            stepper(aiText("Give up after"),AINumber.seconds(p.network.timeout),$p.network.timeout,10...600,10); PlateLine()
            PlateRow(title:aiText("Try again")) { Stepper(L10n.number(p.network.retries),value:$p.network.retries,in:0...10).fixedSize().font(.face(.body)).monospacedDigit() }; PlateLine()
            PlateRow(title:aiText("At the same time")) { Stepper(L10n.number(p.network.parallel),value:$p.network.parallel,in:1...32).fixedSize().font(.face(.body)).monospacedDigit() }; PlateLine()
            PlateRow(title:aiText("Questions a minute")) { Choice(aiText("Questions a minute"),selection:$p.network.pace) { Text(aiText("No limit")).tag(Int?.none); ForEach([5,10,20,30,60,120,300],id:\.self) { Text(L10n.number($0)).tag(Int?.some($0)) } } }; PlateLine()
            RoomField(title:aiText("Proxy"),hint:"http://192.168.1.2:3128",text:Binding(get:{ p.network.proxy ?? "" },set:{ p.network.proxy = $0.isEmpty ? nil : $0 }),code:true); PlateLine()
            RoomField(title:aiText("Trust only this key of the server"),hint:"SHA-256, Base64",text:Binding(get:{ p.network.pin ?? "" },set:{ p.network.pin = $0.isEmpty ? nil : $0 }),code:true)
        }
    }
    private func toggle(_ title:String,_ detail:String,_ on:Binding<Bool>) -> some View { PlateRow(title:title,detail:detail) { Toggle("",isOn:on).labelsHidden().accessibilityLabel(title) } }
    private func stepper(_ title:String,_ value:String,_ bound:Binding<Double>,_ range:ClosedRange<Double>,_ step:Double) -> some View { PlateRow(title:title) { Stepper(value,value:bound,in:range,step:step).fixedSize().font(.face(.body)).monospacedDigit() } }
    @ViewBuilder private func oauth(_ config:AIOAuth) -> some View {
        let fields:[(String,WritableKeyPath<AIOAuth,String>)] = [(aiText("Sign-in address"),\.authorize),(aiText("Token address"),\.token),(aiText("Client ID"),\.client),(aiText("Return address"),\.redirect)]
        ForEach(fields,id:\.0) { one in PlateLine(); RoomField(title:one.0,text:Binding(get:{ config[keyPath:one.1] },set:{ var next = config; next[keyPath:one.1] = $0; p.auth = .oauth(next) }),code:true) }
        PlateLine(); RoomField(title:aiText("Permissions, with spaces between"),text:Binding(get:{ config.scopes.joined(separator:" ") },set:{ var next = config; next.scopes = $0.split(separator:" ").map(String.init); p.auth = .oauth(next) }),code:true)
    }

    // MARK: A language of its own

    @ViewBuilder private var custom:some View {
        let c = Binding(get:{ p.custom ?? AICustom() },set:{ p.custom = $0 })
        Plate(title:aiText("The question"),note:aiText("Between two braces stands what is filled in: model, system, messages, prompt, tools, limit, temperature, stream.")) {
            RoomField(title:aiText("Path"),hint:"/chat",text:c.chat.path,code:true); PlateLine()
            PlateRow(title:aiText("Method")) { Choice(aiText("Method"),selection:c.chat.method) { ForEach(["POST","PUT","GET"],id:\.self) { Text($0).tag($0) } } }; PlateLine()
            PlateRow(title:aiText("The answer comes")) { Choice(aiText("The answer comes"),selection:c.chat.flow) { Text(aiText("All at once")).tag(AICustom.Flow.whole); Text("SSE").tag(AICustom.Flow.sse); Text("NDJSON").tag(AICustom.Flow.lines); Text("WebSocket").tag(AICustom.Flow.socket) } }; PlateLine()
            JSONField(title:aiText("Body"),value:Binding(get:{ c.wrappedValue.chat.body },set:{ c.wrappedValue.chat.body = $0 ?? [:] }))
        }
        Plate(title:aiText("Where to read the answer"),note:aiText("JSONPath, such as $.choices[0].delta.content")) {
            let fields:[(String,WritableKeyPath<AICustom.Reading,String>)] = [(aiText("Next words"),\.text),(aiText("Whole text"),\.whole),(aiText("Thoughts"),\.thinking),(aiText("Tool, ID"),\.callID),(aiText("Tool, name"),\.callName),(aiText("Tool, arguments"),\.callArguments),(aiText("Tokens read"),\.input),(aiText("Tokens written"),\.output),(aiText("Tokens from cache"),\.cached),(aiText("Why it stopped"),\.stop),(aiText("Error"),\.fault),(aiText("Text that ends it"),\.end)]
            ForEach(Array(fields.enumerated()),id:\.offset) { at,one in
                if at > 0 { PlateLine() }
                RoomField(title:one.0,text:Binding(get:{ c.wrappedValue.reading[keyPath:one.1] },set:{ c.wrappedValue.reading[keyPath:one.1] = $0 }),code:true)
            }
        }
        Plate(title:aiText("How a message is written")) {
            let fields:[(String,WritableKeyPath<AICustom.Saying,String>)] = [(aiText("Field for who speaks"),\.role),(aiText("Field for the words"),\.content),(aiText("Name for you"),\.user),(aiText("Name for the model"),\.assistant),(aiText("Name for the rules"),\.system),(aiText("Name for tools"),\.tool)]
            ForEach(Array(fields.enumerated()),id:\.offset) { at,one in
                if at > 0 { PlateLine() }
                RoomField(title:one.0,text:Binding(get:{ c.wrappedValue.saying[keyPath:one.1] },set:{ c.wrappedValue.saying[keyPath:one.1] = $0 }),code:true)
            }
            PlateLine(); toggle(aiText("Rules stand apart"),"",c.saying.separateSystem)
        }
        Plate(title:aiText("List of models"),note:aiText("Leave the path empty and write the models in by hand.")) {
            RoomField(title:aiText("Path"),hint:"/models",text:Binding(get:{ c.wrappedValue.list?.path ?? "" },set:{ path in if path.isEmpty { c.wrappedValue.list = nil } else { var call = c.wrappedValue.list ?? .init(); call.method = "GET"; call.flow = .whole; call.path = path; c.wrappedValue.list = call } }),code:true)
            if c.wrappedValue.list != nil {
                PlateLine(); RoomField(title:aiText("Names"),hint:"$.data[*].id",text:c.listNames,code:true)
                PlateLine(); RoomField(title:aiText("Titles"),text:c.listTitles,code:true)
                PlateLine(); RoomField(title:aiText("Reads at most, in tokens"),text:c.listContext,code:true)
            }
        }
        Plate(title:aiText("What it can do")) {
            ForEach(AIAbility.allCases,id:\.self) { one in
                if one != AIAbility.allCases.first { PlateLine() }
                toggle(one.title,"",Binding(get:{ c.wrappedValue.abilities.contains(one) },set:{ on in c.wrappedValue.abilities.removeAll { $0 == one }; if on { c.wrappedValue.abilities.append(one) } }))
            }
        }
    }

    // MARK: Trying it

    @ViewBuilder private var trials:some View {
        Plate(title:aiText("Try it"),note:aiText("The preview is not sent. A test goes to the address above.")) {
            PlateRow(icon:"eye",title:aiText("Show the request")) { store.act { shown = try Self.words(AIAdapters.of(current().dialect).preview(example(),AILine(provider:current(),secret:AISecret(),transport:AIHub.transport))) } }
            if !shown.isEmpty { PlateLine(); Text(shown).font(.system(.footnote,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(16) }
            PlateLine(inset:54)
            PlateRow(icon:"waveform.path.ecg",title:aiText("Test the connection")) { test() }
            if !steps.isEmpty { PlateLine(inset:54); TestSteps(steps:steps) }
        }
        if p.dialect == .custom, !json {
            Plate(title:aiText("Read a sample"),note:aiText("Paste an answer of the service and see what is found in it.")) {
                RoomField(title:aiText("Answer"),text:$sample,tall:true,code:true); PlateLine()
                PlateRow(icon:"text.magnifyingglass",title:aiText("Read it")) {
                    store.act {
                        let c = p.custom ?? AICustom(), found = try AIReadingTrial(c.reading).run(sample,flow:c.chat.flow)
                        let lines = found.flatMap { $0 }.filter { !$0.values.isEmpty }.map { $0.field + ": " + $0.values.map { $0.text ?? $0.string }.joined(separator:", ") }
                        trial = lines.isEmpty ? aiText("None of the paths found anything.") : lines.joined(separator:"\n")
                    }
                }
                if !trial.isEmpty { PlateLine(); Text(trial).font(.system(.footnote,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(16) }
            }
        }
    }
    private func example() -> AIRequest { AIRequest(model:p.models.first?.name ?? store.state.models(p.id).first?.name ?? "model",system:aiText("Answer briefly."),messages:[AIMessage(.user,aiText("Hello"))]) }
    private static func words(_ r:URLRequest) -> String {
        var lines = [(r.httpMethod ?? "GET") + " " + (r.url?.absoluteString ?? "")]
        lines += (r.allHTTPHeaderFields ?? [:]).sorted { $0.key < $1.key }.map { $0.key + ": " + $0.value }
        if let body = r.httpBody, let any = try? JSONSerialization.jsonObject(with:body), let nice = try? JSONSerialization.data(withJSONObject:any,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]) { lines += ["",String(decoding:nice,as:UTF8.self)] }
        return lines.joined(separator:"\n")
    }
    private func test() {
        store.act {
            let now = try current(), key = id == nil ? secret : (try? await AIHub.shared.engine().registry.keys.next(now)) ?? AISecret()
            steps = try await AIDiagnosis(line:AILine(provider:now,secret:key,transport:AIHub.transport)).run()
        }
    }

    // MARK: Keeping it

    private func start() {
        guard !ready else { return }; ready = true
        if let id, let known = store.state.provider(id) { p = known; return }
        if let draft = BuilderDraft.waiting { p = draft.provider; if let key = draft.key { secret = key }; missing = draft.missing; BuilderDraft.waiting = nil } else { p.dialect = .openAIChat; p.auth = .bearer }
        p.isOn = true
    }
    /// What is written there now, whichever way it is shown.
    private func current() throws -> AIProvider {
        guard json else { return p }
        var next = try AIProfile.parse(Data(source.utf8)).provider
        if next.base == Self.sample { next.base = "" }
        next.id = p.id; next.isOn = p.isOn; next.grants = p.grants; next.network.proxy = p.network.proxy; next.network.plain = p.network.plain && next.reach != .internet
        for i in next.models.indices { next.models[i].provider = p.id }
        return next
    }
    /// An empty form still shows how a service is written down. This address is reserved for examples and is never kept.
    private static let sample = "https://api.example.com/v1"
    private func turn(_ on:Bool) {
        guard on != json else { return }
        store.act {
            if on {
                var shown = p; if shown.base.isEmpty { shown.base = Self.sample }
                let data = try AIProfile.export(shown).data, any = try JSONSerialization.jsonObject(with:data)
                source = String(decoding:try JSONSerialization.data(withJSONObject:any,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]),as:UTF8.self)
            } else { p = try current() }
            withAnimation(.snappy(duration:0.26)) { json = on }
        }
    }
    private func save() {
        working = true
        store.act {
            defer { working = false }
            var next = try current(); if next.name.isEmpty { next.name = URL(string:next.base)?.host() ?? "API" }
            if id == nil {
                let hasKey = !secret.key.isEmpty || !secret.headers.isEmpty
                done(try await AIConnect.join(next,hasKey ? secret : nil))
            } else {
                // A changed address or sign-in drops the keys, so that they never go to a place they were not given for.
                let before = (try? AIHub.shared.engine().registry.keys.vault.accounts(next.id).count) ?? 0
                try await AIHub.shared.keep(next)
                let after = (try? AIHub.shared.engine().registry.keys.vault.accounts(next.id).count) ?? 0
                if after < before { store.fault = aiText("The address or the sign-in changed, so the keys were removed. Add them again.") }
                p = next
            }
            TouchFeedback.shared.play(.success)
        }
    }
    private var dialect:Binding<AIDialect> { Binding(get:{ p.dialect },set:{ p.dialect = $0; if $0 == .custom, p.custom == nil { p.custom = AICustom() } }) }
    private enum Sign:CaseIterable { case none, bearer, header, query, basic, oauth, aws, google
        var title:String { switch self { case .none: aiText("Nothing"); case .bearer: "Bearer"; case .header: aiText("A header"); case .query: aiText("In the address"); case .basic: aiText("Name and password"); case .oauth: "OAuth 2.0"; case .aws: "AWS SigV4"; case .google: aiText("Google service account") } } }
    private var sign:Binding<Sign> {
        Binding(get:{ switch p.auth { case .none: .none; case .bearer: .bearer; case .header: .header; case .query: .query; case .basic: .basic; case .oauth: .oauth; case .aws: .aws; case .google: .google } },
                set:{ now in p.auth = switch now { case .none: .none; case .bearer: .bearer; case .header: .header(name:"X-API-Key",prefix:""); case .query: .query(name:"key"); case .basic: .basic; case .oauth: .oauth(AIOAuth(authorize:"",token:"",client:"",redirect:"veloxity-provider://signed-in",audience:nil)); case .aws: .aws; case .google: .google } })
    }
}
extension AIDialect {
    var title:String { switch self { case .openAIChat: "OpenAI Chat"; case .openAIResponses: "OpenAI Responses"; case .anthropic: "Anthropic Messages"; case .gemini: "Gemini"; case .ollama: "Ollama"; case .cohere: "Cohere"; case .bedrock: "Bedrock Converse"; case .replicate: "Replicate"; case .huggingFace: "Hugging Face"; case .cloudflare: "Cloudflare"; case .custom: aiText("Its own") } }
}

/// Names and values, one below the other.
private struct Pairs:View {
    let title:String, note:String?
    @Binding var pairs:[String:String]
    @State private var name = ""
    @State private var value = ""
    var body:some View {
        Plate(title:title,note:note) {
            ForEach(pairs.keys.sorted(),id:\.self) { key in
                HStack(spacing:4) {
                    VStack(alignment:.leading,spacing:2) { Text(key).font(.system(.callout,design:.monospaced)); Text(pairs[key] ?? "").font(.system(.footnote,design:.monospaced)).foregroundStyle(SheetKit.soft).lineLimit(2) }.frame(maxWidth:.infinity,alignment:.leading)
                    Button { pairs[key] = nil } label:{ Mark(name:"xmark",size:15).frame(width:44,height:44) }.foregroundStyle(SheetKit.soft).accessibilityLabel(L10n.string("Remove",table:.common) + ", " + key)
                }.padding(.leading,16).padding(.trailing,4).frame(minHeight:56)
                PlateLine()
            }
            HStack(spacing:8) {
                TextField(aiText("Name"),text:$name); TextField(aiText("Value"),text:$value).onSubmit(add)
                Button(action:add) { Mark(name:"plus",size:19).frame(width:44,height:44) }.disabled(name.isEmpty).accessibilityLabel(L10n.string("Add",table:.common))
            }.font(.system(.callout,design:.monospaced)).autocorrectionDisabled().textInputAutocapitalization(.never).padding(.leading,16).padding(.trailing,4).frame(minHeight:54)
        }
    }
    private func add() { guard !name.isEmpty else { return }; pairs[name.trimmingCharacters(in:.whitespaces)] = value; name = ""; value = "" }
}
/// JSON that is only taken over when it can be read.
private struct JSONField:View {
    let title:String
    @Binding var value:AIJSON?
    @State private var text = ""
    @State private var wrong = false
    @State private var ready = false
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            RoomField(title:title,hint:"{ }",text:$text,tall:true,code:true)
            if wrong { Text(aiText("This is not valid JSON yet.")).font(.face(.footnote)).foregroundStyle(.red).padding(.horizontal,16).padding(.bottom,12) }
        }
        .onAppear { guard !ready else { return }; ready = true; if let value, value != [:], let data = try? JSONSerialization.data(withJSONObject:value.any,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]) { text = String(decoding:data,as:UTF8.self) } }
        .onChange(of:text) { _,now in
            if now.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { value = nil; wrong = false; return }
            if let read = AIJSON(now), read.object != nil { value = read; wrong = false } else { wrong = true }
        }
    }
}
private struct IconPick:View {
    let chosen:String?, choose:(String?)->Void, close:()->Void
    private static let drawings = ["server.rack","cpu","brain","sparkles","globe","house","desktopcomputer","cube","star","flask","terminal","cloud","waveform","eye","photo","book","graduationcap","suitcase","wrench"]
    var body:some View {
        SheetPage(title:aiText("Icon"),close:close) {
            grid(Self.drawings) { Mark(name:$0,size:26) }
            grid(AICatalogue.all.map(\.id).filter { UIImage(named:"brand." + $0) != nil }) { BrandMark(service:$0,size:28) }
        }
    }
    private func grid<V:View>(_ names:[String],@ViewBuilder _ draw:@escaping (String)->V) -> some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:62),spacing:10)],spacing:10) {
            ForEach(names,id:\.self) { name in
                Button { choose(name) } label:{ draw(name).frame(maxWidth:.infinity,minHeight:62).background(SheetKit.plate,in:.rect(cornerRadius:18,style:.continuous)).overlay { if name == chosen { RoundedRectangle(cornerRadius:18,style:.continuous).strokeBorder(SheetKit.tint,lineWidth:2) } } }.buttonStyle(.plain).accessibilityLabel(AICatalogue.entry(name)?.name ?? name)
            }
        }
    }
}

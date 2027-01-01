import Foundation
import Security

/// Takes over the connections from before there was an engine. They lay in one Keychain item with their keys.
enum AIMigration {
    struct Old:Codable {
        var id = UUID()
        var name = "", base = "", key = "", headers = "", model = "", parameters = "", routes = ""
        var api = "automatic", reasoning = "auto"
        var timeout = 90
        var fallback:UUID?
    }
    static let done = "directProvider.moved"
    private static var item:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"si.veloxity.direct-providers.v1",
         kSecAttrAccount as String:"profiles",kSecAttrSynchronizable as String:false]
    }

    static func run(_ engine:AIEngine) {
        guard !UserDefaults.standard.bool(forKey:done) else { return }
        var query = item, value:CFTypeRef?
        query[kSecReturnData as String] = true
        let status = SecItemCopyMatching(query as CFDictionary,&value)
        if status == errSecItemNotFound { UserDefaults.standard.set(true,forKey:done); return }
        // Locked: the next start tries again.
        guard status == errSecSuccess, let data = value as? Data, let old = try? JSONDecoder().decode([Old].self,from:data) else { return }
        let selected = UserDefaults.standard.string(forKey:CustomProvider.selection)
        let finished = DispatchSemaphore(value:0)
        Task.detached {
            defer { finished.signal() }
            do {
                try await move(old,selected:selected,to:engine)
                // Only when every key can be read back from its new place is the old item let go.
                for one in old where !one.key.isEmpty {
                    guard try engine.registry.keys.vault.accounts(one.id).first?.key == one.key else { return }
                }
                if UserDefaults.standard.string(forKey:AIHub.space) == nil, let selected { UserDefaults.standard.set(selected,forKey:AIHub.space) }
                SecItemDelete(item as CFDictionary)
                UserDefaults.standard.set(true,forKey:done)
            } catch {}
        }
        finished.wait()
    }

    static func move(_ old:[Old],selected:String?,to engine:AIEngine) async throws {
        for one in old {
            let (provider,secret) = change(one)
            try await engine.registry.put(provider)
            try engine.registry.keys.vault.replace(provider.id,with:provider.auth == .none ? [] : [secret])
        }
        guard let main = old.first(where:{ $0.id.uuidString == selected }) ?? old.first else { return }
        var routing = engine.registry.snapshot.value.routing
        let spare = old.first { $0.id == main.fallback && $0.id != main.id }
        func place(_ one:Old,_ mode:String) -> AIPlace? {
            let name = map(one.routes)[mode] ?? (mode == "chat" ? one.model : "")
            return name.isEmpty ? nil : .model(.init(provider:one.id,name:name))
        }
        for (mode,task) in tasks {
            let list = [place(main,mode),spare.flatMap { place($0,mode) }].compactMap { $0 }
            if !list.isEmpty { routing.choices[task] = list }
        }
        try await engine.registry.configure(routing)
    }
    static let tasks:[(String,AITask)] = [("chat",.chat),("dot",.companion),("voice",.voice),("thinking",.reasoning),("vision",.vision),
                                          ("research",.research),("image",.image),("embeddings",.embeddings),("speech",.speech),("transcription",.transcription)]
    private static func map(_ json:String) -> [String:String] {
        (try? JSONSerialization.jsonObject(with:Data(json.utf8))) as? [String:String] ?? [:]
    }
    /// A service that is known by its address is spoken to in its own way from now on.
    static func change(_ one:Old) -> (AIProvider,AISecret) {
        let host = URL(string:one.base)?.host()?.lowercased()
        let entry = AICatalogue.all.first { !$0.local && !$0.base.contains("{") && URL(string:$0.base)?.host()?.lowercased() == host && host != nil }
        var p = (try? entry?.provider()) ?? AIProvider()
        p.id = one.id
        p.name = one.name.isEmpty ? host ?? "API" : one.name
        if entry == nil { p.base = one.base; p.service = "other"; p.dialect = .openAIChat; p.auth = .bearer }
        if p.dialect == .openAIResponses, one.api == "chat" { p.dialect = .openAIChat }
        if entry == nil, one.api == "responses" { p.dialect = .openAIResponses }
        if one.key.isEmpty { p.auth = .none }
        p.extra = one.parameters.isEmpty ? nil : AIJSON(one.parameters)
        p.effort = AIRequest.Effort(rawValue:one.reasoning).flatMap { $0 == .auto ? nil : $0 }
        p.network.timeout = Double(min(600,max(5,one.timeout)))
        p.isOn = true
        // What these connections were given before. Everything else is asked for first.
        for kind in [AIDatum.conversation,.photos,.documents,.toolResults,.audio] { p.grants.answers[kind] = .allow }
        let names = [one.model] + map(one.routes).values.sorted()
        var seen = Set<String>()
        p.models = names.filter { !$0.isEmpty && seen.insert($0).inserted }.map { AIModel(name:$0,provider:one.id) }
        for (mode,task) in tasks {
            // The person chose it for this, so it can do it.
            guard let name = map(one.routes)[mode], let i = p.models.firstIndex(where:{ $0.name == name }) else { continue }
            p.models[i].facts[task.ability] = .init(answer:.yes,source:.person)
        }
        var secret = AISecret(); secret.key = one.key
        for (name,value) in map(one.headers) where !p.headers.keys.contains(where:{ $0.lowercased() == name.lowercased() }) { secret.headers[name] = value }
        return (p,secret)
    }
}

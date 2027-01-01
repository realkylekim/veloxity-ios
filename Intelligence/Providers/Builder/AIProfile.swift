import Foundation

enum AIProfile {
    private struct Envelope:Codable { let version:Int, provider:AIProvider }
    struct Imported:Sendable { var provider:AIProvider; let untrusted = true; var omitted:[String] }

    static func sensitive(_ name:String,_ value:String = "") -> Bool {
        let n = name.lowercased().filter { $0.isLetter || $0.isNumber }
        if ["maxtokens","maxoutputtokens","maxcompletiontokens","inputtokens","outputtokens","mintokens"].contains(n),value.isEmpty || value == "{{limit}}" || Int(value) != nil { return false }
        let v = value.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        return ["sig","code","jwt","pwd","pass","auth","credential","apikey","key"].contains(n)
            || ["token","authorization","secret","cookie","signature","password","passwd","apikey","accesskey","sessionid","credential","xauth","privatekey","securitykey","subscriptionkey"].contains(where:n.contains)
            || n.hasSuffix("key") || ["bearer ","basic ","sk-","ghp_","github_pat_","eyj","aiza","hf_","-----begin"].contains(where:v.hasPrefix)
    }
    private static func clean(_ original:AIProvider) throws -> (AIProvider,[String]) {
        var p = original, omitted:[String] = []
        let invalid = AIBuilderHTTP.invalid
        var hidden = Set<String>()
        switch p.auth {
        case .header(let name,let prefix):
            try AIBuilderHTTP.header(name,prefix)
            guard prefix.count <= 32,prefix.isEmpty || (prefix.last == " " && prefix.dropLast().allSatisfy({ $0.isLetter || $0 == "-" })) else { throw invalid }
            hidden.insert(name.lowercased())
        case .query(let name): guard !name.isEmpty else { throw invalid }; hidden.insert(name.lowercased())
        case .oauth(let o):
            for a in [o.authorize,o.token,o.device].compactMap({$0}) {
                guard try AIBuilderHTTP.address(a).scheme == "https" else { throw invalid }
            }
            guard !o.client.isEmpty,let redirect = URLComponents(string:o.redirect),redirect.scheme != nil,redirect.user == nil,
                  redirect.password == nil,redirect.query == nil,redirect.fragment == nil else { throw invalid }
        default: break
        }
        func remove(_ group:String,_ k:String,_ v:String) -> Bool {
            if sensitive(k,v) || hidden.contains(k.lowercased()) { omitted.append(group+"."+k); return true }
            return false
        }
        func url(_ raw:String,_ group:String) throws -> String {
            guard var c = URLComponents(string:raw) else { throw invalid }
            if c.user != nil || c.password != nil { omitted.append(group+".userinfo"); c.user = nil; c.password = nil }
            let q = (c.queryItems ?? []).filter { !remove(group,$0.name,$0.value ?? "") }
            c.queryItems = q.isEmpty ? nil : q
            guard let s = c.string else { throw invalid }
            return s
        }
        func body(_ v:AIJSON,_ depth:Int = 0) throws -> AIJSON {
            guard depth < 64 else { throw invalid }
            if let a = v.list { return .list(try a.map { try body($0,depth+1) }) }
            if let obj = v.object {
                return .object(try obj.filter { !remove("body",$0.key,$0.value.text ?? "") }.mapValues { try body($0,depth+1) })
            }
            if sensitive("",v.text ?? "") { omitted.append("body.value"); return .null }
            return v
        }
        func fields(_ d:[String:String],_ group:String) throws -> [String:String] {
            guard d.count <= 128 else { throw invalid }
            var names = Set<String>()
            return try d.filter { k,v in
                if remove(group,k,v) { return false }
                guard !k.isEmpty,k.count < 256,v.utf8.count <= 8192,names.insert(k.lowercased()).inserted else { throw invalid }
                if group.hasSuffix("headers") { try AIBuilderHTTP.header(k,v) }
                return true
            }
        }
        p.base = try url(p.base,"base")
        if var c = URLComponents(string:p.base),let items = c.queryItems {
            for item in items { p.query[item.name] = item.value ?? "" }
            c.query = nil; p.base = c.string ?? ""
        }
        _ = try AIBuilderHTTP.address(p.base)
        p.headers = try fields(p.headers,"headers"); p.query = try fields(p.query,"query")
        p.place = try fields(p.place,"place")
        if let extra = p.extra { p.extra = try body(extra) }
        if p.network.proxy != nil { p.network.proxy = nil; omitted.append("proxy") }
        guard (0.1...3600).contains(p.network.timeout),(0...10).contains(p.network.retries),
              (1...128).contains(p.network.parallel),(1...1_000_000).contains(p.network.pace ?? 1),
              p.network.pin.map({ Data(base64Encoded:$0)?.count == 32 }) ?? true,
              p.dialect != .custom || p.custom != nil,p.name.count <= 256,p.models.count <= 10_000,
              p.models.allSatisfy({ !$0.name.isEmpty && ($0.context ?? 1) > 0 && ($0.limit ?? 1) > 0 &&
                  ($0.price?.input ?? 0) >= 0 && ($0.price?.output ?? 0) >= 0 && ($0.price?.cached ?? 0) >= 0 && ($0.price?.cacheWritten ?? 0) >= 0 }),
              Set(p.models.map(\.name)).count == p.models.count else { throw invalid }
        if var custom = p.custom {
            func call(_ original:AICustom.Call) throws -> AICustom.Call {
                var a = original
                a.headers = try fields(a.headers,"call.headers"); a.path = try url(a.path,"call")
                a.body = try body(a.body)
                _ = try AIBuilderHTTP.request(p,a.path,a.method,a.headers)
                return a
            }
            custom.chat = try call(custom.chat)
            custom.list = try custom.list.map(call)
            custom.embeddings = try custom.embeddings.map(call)
            guard custom.saying.role != custom.saying.content,!custom.saying.role.isEmpty,!custom.saying.content.isEmpty,
                  custom.list == nil || !custom.listNames.isEmpty,custom.embeddings == nil || !custom.embeddingsVectors.isEmpty else { throw invalid }
            _ = try AIReadingTrial(custom.reading)
            for path in [custom.listNames,custom.listTitles,custom.listContext,custom.embeddingsVectors] where !path.isEmpty { _ = try AIJSONPath(path) }
            p.custom = custom
        }
        return (p,omitted.sorted())
    }
    static func export(_ provider:AIProvider) throws -> (data:Data,omitted:[String]) {
        let (p,removed) = try clean(provider)
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        let data = try e.encode(Envelope(version:1,provider:p))
        guard data.count <= 8 << 20 else { throw AIBuilderHTTP.large }
        return (data,removed)
    }
    static func parse(_ data:Data) throws -> Imported {
        guard data.count <= 8 << 20,let v = try? JSONDecoder().decode(Envelope.self,from:data),v.version == 1 else {
            throw AIFault(.setup,"Invalid profile or unsupported version.")
        }
        var (p,removed) = try clean(v.provider)
        p.id = UUID(); p.isOn = false; p.network.plain = false
        p.grants = AIGrants(answers:p.grants.answers.filter { $0.value == .never },masks:true,previews:true)
        for i in p.models.indices { p.models[i].provider = p.id }
        return Imported(provider:p,omitted:removed)
    }
}

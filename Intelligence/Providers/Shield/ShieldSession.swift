import Foundation
import NaturalLanguage

struct ShieldSession:Sendable,CustomReflectable {
    struct Entry:Codable,Sendable {
        var original:String, instead:String, kind:ShieldKind
    }
    struct Mapping:Codable,Sendable,CustomReflectable {
        var entries:[String:Entry] = [:], ownedHosts:Set<String> = []
        var shift = Int.random(in:8...48) * (Bool.random() ? 7 : -7)
        var customMirror:Mirror { Mirror(self,children:[:]) }
    }
    var mapping = Mapping()
    var mode = ShieldMode.automatic, kinds = Set(ShieldKind.allCases)
    var words:[ShieldWord] = [], known:[ShieldKnown] = [], keep:Set<String> = []
    var names:(any ShieldNaming)?
    var restores = true
    /// Lines the app itself has written for the model. A capital letter in them names nobody.
    var own:Set<String> = []
    var counts:[ShieldKind:Int] = [:], items:[String] = []
    var count:Int { counts.values.reduce(0,+) }
    var customMirror:Mirror { Mirror(self,children:[:]) }
    private var reserved = "", language = "en"
    private var prepared:[String:[ShieldFinding]] = [:]
    init(mode:ShieldMode = .automatic,kinds:Set<ShieldKind> = Set(ShieldKind.allCases),words:[ShieldWord] = [],
         known:[ShieldKnown] = [],keep:Set<String> = [],names:(any ShieldNaming)? = nil,mapping:Mapping = Mapping()) {
        self.mode = mode; self.kinds = kinds; self.words = words; self.known = known
        self.keep = keep; self.names = names; self.mapping = mapping
    }
    private var faker:ShieldFaker { ShieldFaker(language:language,shift:mapping.shift,mode:mode) }
    private func detect(_ s:String) -> [ShieldFinding] {
        meant(s,ShieldDetector().find(s,mode:mode,kinds:kinds,words:words,known:known,keep:keep,names:names))
    }
    /// Without the guesses in lines the app has written. What the person or their own data names stays covered there too.
    private func meant(_ s:String,_ all:[ShieldFinding]) -> [ShieldFinding] {
        guard !own.isEmpty, !all.isEmpty else { return all }
        let whole = s as NSString, sure = Set((known.flatMap { [$0.text] + $0.aliases } + words.filter { !$0.pattern }.map(\.text)).map { $0.lowercased() })
        return all.filter { hit in
            guard [.person,.organization,.project,.address,.host].contains(hit.kind) else { return true }
            let line = whole.substring(with:whole.lineRange(for:NSRange(hit.range))).trimmingCharacters(in:.whitespacesAndNewlines)
            guard own.contains(line) else { return true }
            let raw = whole.substring(with:NSRange(hit.range))
            return sure.contains(raw.lowercased()) || words.contains { $0.pattern && raw.range(of:$0.text,options:.regularExpression) != nil }
        }
    }
    /// What the app has written, line by line.
    static func lines(_ text:String) -> Set<String> { Set(text.split(whereSeparator:\.isNewline).map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }.filter { !$0.isEmpty }) }
    private mutating func plan(_ texts:[String]) {
        reserved = (texts + known.flatMap { [$0.text]+$0.aliases } + words.map(\.text) + Array(keep)).joined(separator:"\n").lowercased()
        prepared = [:]
        // A surname in an instruction may refer to a full name in a later tool result.
        for s in texts where !s.isEmpty && prepared[s] == nil {
            let findings = detect(s)
            prepared[s] = findings
            guard findings.contains(where:{ $0.kind == .person }) else { continue }
            language = NLLanguageRecognizer.dominantLanguage(for:s)?.rawValue ?? "en"
            for f in findings where f.kind == .person {
                let raw = (s as NSString).substring(with:NSRange(f.range))
                if EntityResolver.parts(raw).count > 1 { _ = substitute(raw,.person) }
            }
        }
    }
    private func available(_ value:String,_ raw:String) -> Bool {
        let key = value.lowercased()
        guard !key.isEmpty, !reserved.contains(key), !key.contains(raw.lowercased()),
              !value.contains(where:{ "\"'\\\r\n".contains($0) }),
              !known.contains(where:{ !$0.text.isEmpty && key.contains($0.text.lowercased()) }) else { return false }
        return !mapping.entries.values.contains { item in
            let v = item.instead.lowercased()
            return v.contains(key) || key.contains(v) || key == item.original.lowercased()
        }
    }
    private mutating func substitute(_ raw:String,_ kind:ShieldKind) -> String {
        if let value = mapping.entries[raw] {
            if kind == .credential { mapping.entries[raw]?.kind = .credential }
            return value.instead
        }
        var proposed = words.first { word in
            guard !word.instead.isEmpty else { return false }
            return word.pattern ? raw.range(of:word.text,options:.regularExpression) != nil : word.text.lowercased() == raw.lowercased()
        }?.instead
        let resolver = EntityResolver(mapping)
        if kind == .person || kind == .email {
            if let related = resolver.related(raw,kind), !reserved.contains(related.lowercased()),
               !mapping.entries.values.contains(where:{ $0.instead.lowercased() == related.lowercased() && $0.original.lowercased() != raw.lowercased() }) {
                mapping.entries[raw] = Entry(original:raw,instead:related,kind:kind)
                return related
            }
        }
        var subnet:String?
        if kind == .ip && raw.contains(".") {
            let prefix = raw.split(separator:".").dropLast()
            let sibling = mapping.entries.values.first { $0.kind == .ip && $0.original.split(separator:".").dropLast() == prefix }
            subnet = sibling?.instead.split(separator:".").dropLast().joined(separator:".")
        }
        var value = ""
        for _ in 0..<48 {
            value = proposed ?? faker.make(kind,raw,subnet:subnet); proposed = nil
            let aliases = kind == .person ? EntityResolver.parts(value) : []
            if available(value,raw) && (aliases.count < 2 || Set(aliases).count == aliases.count && aliases.allSatisfy({ available($0,raw) })) { break }
            value = ""
        }
        // Exhausting a small format must never pass through a secret.
        if value.isEmpty { value = "safe" + UUID().uuidString.replacingOccurrences(of:"-",with:"") }
        mapping.entries[raw] = Entry(original:raw,instead:value,kind:kind)
        return value
    }
    mutating func preview(_ text:String) -> ShieldResult {
        plan([text])
        defer { prepared = [:]; reserved = "" }
        return render(text,user:true)
    }
    private mutating func render(_ text:String,description:Bool = false,secret:Bool = false,user:Bool = false) -> ShieldResult {
        let ns = text as NSString
        var result = ShieldResult(original:text,text:"",spans:[])
        guard ns.length > 0 else { return result }
        let base = prepared[text] ?? detect(text)
        var candidates = base.map { ShieldDetector.Candidate(hit:$0,strength:$0.kind == .credential ? 155 : 110) }
        if !description {
            candidates += EntityResolver(mapping).mentions(text,mode:mode)
        } else {
            candidates.removeAll { c in
                let raw = ns.substring(with:NSRange(c.hit.range))
                return c.hit.kind != .credential && !words.contains { w in
                    w.pattern ? raw.range(of:w.text,options:.regularExpression) != nil : raw.lowercased() == w.text.lowercased()
                }
            }
        }
        let findings = secret ? [ShieldFinding(kind:.credential,range:0..<ns.length)] :
            candidates.count == base.count && !description ? base : meant(text,ShieldDetector.resolve(text,candidates,mode,kinds,keep))
        if !findings.isEmpty { language = NLLanguageRecognizer.dominantLanguage(for:text)?.rawValue ?? "en" }
        var cursor = 0
        for h in findings {
            let raw = ns.substring(with:NSRange(h.range))
            result.text += ns.substring(with:NSRange(cursor..<h.range.lowerBound))
            let start = result.text.utf16.count, fake = substitute(raw,h.kind)
            if user && (h.kind == .host || h.kind == .ip) { mapping.ownedHosts.insert(fake.lowercased()) }
            result.text += fake; cursor = h.range.upperBound
            counts[h.kind,default:0] += 1; items.append(raw)
            result.spans.append(ShieldSpan(kind:h.kind,original:raw,instead:fake,from:h.range,to:start..<result.text.utf16.count))
        }
        result.text += ns.substring(from:cursor)
        return result
    }
    static func secret(_ name:String) -> Bool {
        ["password","passwords","passwd","pwd","密碼","密码","パスワード","비밀번호","motdepasse","passwort","contraseña",
         "senha","wachtwoord","كلمةالمرور","סיסמה","apikey","token","secret","accesstoken","refreshtoken","authorization",
         "cookie","clientsecret","privatekey"].contains(name.lowercased().filter(\.isLetter))
    }
    private mutating func fields(_ json:AIJSON,schema:Bool = false,secret:Bool = false) -> AIJSON {
        switch json {
        case .object(let map):
            var out = map
            for (k,v) in map {
                if schema && ["enum","const","required","type","$ref","pattern","format"].contains(k) { continue }
                if schema, k == "properties", let properties = v.object {
                    out[k] = .object(properties.mapValues { fields($0,schema:true) })
                } else {
                    out[k] = fields(v,schema:schema,secret:secret || !schema && Self.secret(k))
                }
            }
            return .object(out)
        case .list(let a): return .list(a.map { fields($0,schema:schema,secret:secret) })
        case .text(let s): return .text(render(s,secret:secret).text)
        default: return json
        }
    }
    static func texts(_ r:AIRequest) -> [String] {
        var texts = [r.system,r.extra.string,r.schema?.string ?? "",r.schemaName]+r.stops
        for t in r.tools { texts += [t.name,t.about,t.schema.string] }
        for part in r.messages.flatMap(\.parts) {
            switch part {
            case .text(let t): texts.append(t)
            case .media(let m): texts.append(m.name ?? "")
            case .result(let v): texts += [v.id,v.text]+v.media.compactMap(\.name)
            case .call(let c): texts += [c.id,c.arguments.string,c.broken ?? ""]
            case .thinking: break
            }
        }
        return texts
    }
    mutating func cover(_ r:AIRequest) -> AIRequest {
        plan(Self.texts(r))
        defer { prepared = [:]; reserved = "" }
        var out = r
        out.system = render(r.system).text
        out.extra = fields(r.extra)
        out.schema = r.schema.map { fields($0,schema:true) }
        out.schemaName = render(r.schemaName).text
        out.tools = r.tools.map { AIToolSpec(name:$0.name,about:render($0.about,description:true).text,schema:fields($0.schema,schema:true)) }
        out.stops = r.stops.map { render($0).text }
        out.messages = r.messages.map { m in AIMessage(m.role,m.parts.map { part in
            switch part {
            case .text(let t): return .text(render(t,user:m.role == .user).text)
            case .media(var v): v.name = v.name.map { render($0).text }; return .media(v)
            case .call(var c):
                c.id = render(c.id).text; c.arguments = fields(c.arguments); c.broken = c.broken.map { render($0).text }
                return .call(c)
            case .result(var v):
                v.id = render(v.id).text; v.text = render(v.text).text
                for i in v.media.indices { v.media[i].name = v.media[i].name.map { render($0).text } }
                return .result(v)
            case .thinking: return part
            }
        }) }
        return out
    }
    func restore(_ text:String,limit:Int = AIEventState.eventLimit) throws -> String {
        guard text.utf8.count <= limit else { throw AIFault(.tooLong,"Restored value too large.") }
        guard restores else { return text }
        var stream = ShieldRestorer(self)
        let result = try stream.feed(text) + stream.finish()
        guard result.utf8.count <= limit else { throw AIFault(.tooLong,"Restored value too large.") }
        return result
    }
}

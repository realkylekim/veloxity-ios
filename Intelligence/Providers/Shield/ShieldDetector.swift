import Foundation
import CryptoKit
import NaturalLanguage
import Darwin

struct ShieldDetector:Sendable {
    typealias Hit = ShieldFinding
    struct Candidate:Sendable { var hit:Hit, strength:Int }
    private struct Cache:Sendable {
        var entries:[Data:[Candidate]] = [:], queue:[Data] = [], size = 0
    }
    // Never retain a transcript in the cache. Dynamic knowledge is applied after lookup.
    private static let cache = AICapture(Cache())
    private struct Resolved:Sendable {
        var entries:[Data:[Hit]] = [:], queue:[Data] = [], size = 0
    }
    private static let resolved = AICapture(Resolved())
    static let dataDetector = try? NSDataDetector(types:NSTextCheckingResult.CheckingType.phoneNumber.rawValue |
        NSTextCheckingResult.CheckingType.address.rawValue | NSTextCheckingResult.CheckingType.date.rawValue)
    static let patterns:[(ShieldKind,NSRegularExpression)] = ([
        (.email,#"(?i)[a-z0-9.!#$%&'*+/=?^_{}|~-]{1,128}@[a-z0-9.-]{1,253}\.[a-z]{2,63}"#),
        (.email,#"[\p{L}\d._+-]{1,64}@[\p{L}\d.-]{1,100}\.[\p{L}]{2,12}"#),
        (.bank,#"(?i)(?<![a-z0-9])[a-z]{2}\d{2}(?:[ -]?[a-z0-9]){11,30}"#),
        (.card,#"(?<!\d)\d(?:[ -]?\d){12,18}(?!\d)"#),
        (.coordinates,#"(?<![\d.])[+-]?\d{1,2}\.\d{4,}\s*[,，; ]\s*[+-]?\d{1,3}\.\d{4,}"#),
        (.identity,#"(?i)(?<![a-z0-9])(?:[a-z][1289a-d]\d{8}|\d{17}[\dx]|\d{6}[- ]?[1-8]\d{6}|\d{3}[- ]?\d{2}[- ]?\d{4}|\d{4}[- ]?\d{4}[- ]?\d{4}|\d{3}\.?\d{3}\.?\d{3}-?\d{2}|\d{8}[a-z]|[12] ?\d{2} ?\d{2} ?\d{2} ?\d{3} ?\d{3} ?\d{2}|[a-z]{6}\d\d[a-z]\d\d[a-z]\d{3}[a-z]|[cfghjklmnprtvwxyz][0-9cfghjklmnprtvwxyz]{8}\d)(?![a-z0-9])"#),
        (.identity,#"(?i)(?:passport|licen[cs]e|führerschein|護照|护照|パスポート|여권|駕照|驾照|pasaporte|passaporto|passeport|passaporte|rijbewijs|جواز السفر|דרכון)(?:\s*(?:number|no\.?|號碼|号码|nummer|번호))?[\s:#：=-]*([a-z0-9-]{5,20})"#),
        (.health,#"(?i)(?:MRN|patient (?:id|number)|medical record(?: number)?|病歷號|病历号|患者番号|환자번호|dossier médical|patientennummer|historia clínica|cartella clinica|prontuário|patiëntnummer|رقم الملف الطبي|מספר תיק רפואי)[\s:#=：]*(?:(?:is|est le|ist|es|é|は|는|为)\s*)?([a-z0-9-]{4,30})"#),
        (.device,#"(?i)(?:IMEI|serial(?: number)?|s/n|序號|序列号|シリアル番号|일련번호|n[uú]m[eé]ro (?:de|di) s[eé]rie|seriennummer|serienummer|الرقم التسلسلي|מספר סידורי)[\s:#=：]*(?:(?:is|lautet|는)\s*)?([a-z0-9-]{5,32})"#),
        (.device,#"(?i)(?<![a-f0-9])(?:[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}|(?:[a-f0-9]{2}[:-]){5}[a-f0-9]{2})(?![a-f0-9])"#),
        (.ip,#"(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?!\d|\.\d)"#),
        (.ip,#"(?i)(?<![a-f0-9:])(?:[a-f0-9]{0,4}:){2,8}[a-f0-9]{0,4}(?![a-f0-9:])"#),
        (.host,#"(?i)(?:[a-z0-9_-]+\.)+(?:local|lan|corp|internal|home\.arpa|intranet)(?![a-z0-9_-])|\bintranet\b"#),
        (.host,#"(?i)(?:https?://|\b(?:host|hostname|server)\s?[:=]\s?)([a-z][a-z0-9_-]*)(?![a-z0-9_.-])"#),
        // Without a colon only what looks like the name of a machine: "server on port 80" names nobody.
        (.host,#"(?i)\b(?:host|server|ssh|ping) (?:[a-z][a-z0-9_-]*@)?((?=[a-z0-9_-]*[0-9_-])[a-z][a-z0-9_-]+)(?![a-z0-9_.-])"#),
        (.phone,#"(?<![a-zA-Z\d.])(?:\+?\d{1,3}[ .-]?)?(?:\(\d{1,5}\)[ .-]?)?\d(?:[ .-]?\d){6,14}(?!\d)"#),
        (.date,#"(?<!\d)(?:\d{4}[-/.年]\d{1,2}[-/.月]\d{1,2}日?|\d{1,2}[-/.]\d{1,2}[-/.]\d{4})(?!\d)"#)
    ] as [(ShieldKind,String)]).map { ($0.0,try! NSRegularExpression(pattern:$0.1)) }

    static func scan(_ regex:NSRegularExpression,_ s:String,_ add:(NSRange,String)->Void) {
        let ns = s as NSString
        for m in regex.matches(in:s,range:NSRange(location:0,length:ns.length)) {
            let i = (1..<m.numberOfRanges).first { m.range(at:$0).location != NSNotFound } ?? 0
            let r = m.range(at:i)
            if r.length > 0 { add(r,ns.substring(with:r)) }
        }
    }
    static func before(_ r:NSRange,_ ns:NSString,_ n:Int = 36) -> String {
        let start = max(0,r.location-n)
        return ns.substring(with:NSRange(location:start,length:r.location-start)).lowercased()
    }
    static func base(_ s:String,full:Bool,off:Bool) -> [Candidate] {
        var hash = SHA256()
        hash.update(data:Data([off ? 0 : full ? 2 : 1])); hash.update(data:Data(s.utf8))
        let key = Data(hash.finalize())
        if let found = cache.value.entries[key] { return found }
        let result:[Candidate]
        if off {
            result = details(s,full:full,off:true)
        } else {
            let (fields,entities) = together(s.utf8.count >= 4096,{
                details(s,full:full,off:false)
            },{
                var hits = [Candidate]()
                func add(_ kind:ShieldKind,_ r:NSRange,_ strength:Int) {
                    hits.append(Candidate(hit:Hit(kind:kind,range:r),strength:strength))
                }
                addresses(s,add)
                names(s,full:full,add:add)
                return hits
            })
            result = fields + entities
        }
        if result.count <= 16384 {
            cache.change {
                guard $0.entries[key] == nil else { return }
                while $0.queue.count >= 256 || $0.size + result.count > 65536 {
                    $0.size -= $0.entries.removeValue(forKey:$0.queue.removeFirst())?.count ?? 0
                }
                $0.size += result.count
                $0.queue.append(key); $0.entries[key] = result
            }
        }
        return result
    }

    // Independent passes can share the immutable input. Join before resolving
    // overlaps, preserving the same priority and order on every call.
    private static func together<A:Sendable,B:Sendable>(_ parallel:Bool,_ first:@escaping @Sendable ()->A,
                                                       _ second:()->B) -> (A,B) {
        guard parallel else { return (first(),second()) }
        let value = AICapture<A?>(nil), group = DispatchGroup()
        DispatchQueue.global(qos:.userInitiated).async(group:group) {
            let result = first()
            value.change { $0 = result }
        }
        let b = second()
        group.wait()
        return (value.value!,b)
    }

    private static func details(_ s:String,full:Bool,off:Bool) -> [Candidate] {
        var result:[Candidate] = []
        let ns = s as NSString
        func add(_ kind:ShieldKind,_ r:NSRange,_ strength:Int) {
            result.append(Candidate(hit:Hit(kind:kind,range:r),strength:strength))
        }
        for (name,regex) in AIMask.rules {
            scan(regex,s) { r,v in
                if name == "token" && !AIMask.random(v) { return }
                var range = r
                if name != "token", v.count > 1, v.hasSuffix(".") || v.hasSuffix("。") {
                    let after = NSMaxRange(r)
                    if after == ns.length || ns.substring(with:NSRange(location:after,length:1)).first?.isWhitespace == true {
                        range.length -= 1
                    }
                }
                add(.credential,range,name == "token" ? 65 : 150)
            }
        }
        if off { return result }
        var blocked:[NSRange] = []
        func date(_ r:NSRange) {
            blocked.append(r)
            let prefix = before(r,ns)
            if prefix.range(of:#"(?:birth(?:day| date)?|\bdob|生日|出生|誕生日|생일|naissance|geburtsdatum|nacimiento|nascita|nascimento|geboorte|الميلاد|לידה)[^\d\n]{0,12}$"#,options:.regularExpression) != nil {
                add(.birthday,r,92)
            } else if full { add(.date,r,68) }
        }
        func amount(_ r:NSRange) -> Bool {
            let end = NSMaxRange(r)
            let next = ns.substring(with:NSRange(location:end,length:min(10,ns.length-end)))
            return before(r,ns,10).range(of:#"(?:\p{Sc}|usd|eur|gbp|jpy|cny)\s*$"#,options:.regularExpression) != nil ||
                next.lowercased().range(of:#"^\s*(?:\p{Sc}|元|円|원|euros?|usd|dollars?|mg|mmol|%)"#,options:.regularExpression) != nil
        }
        for (kind,regex) in patterns {
            scan(regex,s) { r,v in
                switch kind {
                case .bank:
                    var value = v
                    while value.count >= 15 {
                        if AIMask.iban(value) { add(kind,NSRange(location:r.location,length:value.utf16.count),95); return }
                        value.removeLast()
                    }
                case .identity:
                    if !amount(r), regex.numberOfCaptureGroups > 0 || ShieldIdentity.valid(v,label:before(r,ns)) { add(kind,r,90) }
                case .card:
                    if AIMask.luhn(v), !amount(r) { add(kind,r,94) }
                case .phone:
                    if !amount(r), v.filter(\.isNumber).count <= 15,
                       v.range(of:#"\d\d"#,options:.regularExpression) != nil { add(kind,r,v.first == "+" ? 86 : 38) } // With a country code it is sure, and no guess may take it.
                case .ip:
                    var buffer = in6_addr()
                    if inet_pton(v.contains(":") ? AF_INET6 : AF_INET,v,&buffer) == 1 { add(kind,r,88) }
                case .date: date(r)
                case .email: add(kind,r,regex.pattern.hasPrefix("(?i)") ? 110 : 109)
                case .host:
                    if !["is","the","to","was","at","a","an","and","as","but","by","for","from","has","if","in","it","not","of","on","or","so","that","this","up","with"].contains(v.lowercased()) { add(kind,r,75) }
                default: add(kind,r,96)
                }
            }
        }
        for m in dataDetector?.matches(in:s,range:NSRange(location:0,length:ns.length)) ?? [] {
            let r = m.range, raw = ns.substring(with:r)
            if m.resultType == .address, m.addressComponents?[.street] != nil { add(.address,r,78) }
            if m.resultType == .phoneNumber, raw.filter(\.isNumber).count >= 7, !amount(r) { add(.phone,r,35) }
            if m.resultType == .date, raw.contains(where:\.isNumber), raw.contains(where:\.isLetter), !raw.contains(":") { date(r) }
        }
        var dates = IndexSet()
        for r in blocked { dates.insert(integersIn:r.location..<NSMaxRange(r)) }
        result.removeAll { $0.hit.kind == .phone && dates.intersects(integersIn:$0.hit.range) }
        return result
    }

    func find(_ text:String,mode:ShieldMode = .automatic,kinds:Set<ShieldKind> = Set(ShieldKind.allCases),
              words:[ShieldWord] = [],known:[ShieldKnown] = [],keep:Set<String> = [],names:(any ShieldNaming)? = nil) -> [Hit] {
        guard !text.isEmpty else { return [] }
        let full = mode == .strict || mode == .custom || mode == .localOnly
        let reusable = names == nil && known.isEmpty && words.isEmpty && keep.isEmpty && mode != .custom
        var digest = Data()
        if reusable {
            var hash = SHA256()
            hash.update(data:Data(mode.rawValue.utf8)); hash.update(data:Data(text.utf8))
            digest = Data(hash.finalize())
            if let result = Self.resolved.value.entries[digest] { return result }
        }
        let tagger = names as? ShieldTagger
        let (fields,predicted) = Self.together(tagger != nil && mode != .off && text.utf8.count >= 4096,{
            Self.base(text,full:full,off:mode == .off)
        },{
            mode == .off ? [] : tagger?.modelNames(in:text)
        })
        var list = fields
        let ns = text as NSString
        func match(_ value:String,_ kind:ShieldKind,_ pattern:Bool,_ score:Int) {
            guard !value.isEmpty else { return }
            let regex = pattern ? value : NSRegularExpression.escapedPattern(for:value)
            if let rx = try? NSRegularExpression(pattern:regex,options:.caseInsensitive) {
                for m in rx.matches(in:text,range:NSRange(location:0,length:ns.length)) where m.range.length > 0 {
                    list.append(Candidate(hit:Hit(kind:kind,range:m.range),strength:score))
                }
            }
        }
        if mode != .off { list += Self.workplaces(text) }
        if mode != .off {
            for w in words { match(w.text,w.kind,w.pattern,124) }
            for item in known { for v in [item.text]+item.aliases { match(v,item.kind,false,102) } }
            // Base detection already considered Apple names.
            let extra = predicted ?? names?.names(in:text) ?? []
            for item in extra {
                if item.range.lowerBound >= 0, item.range.upperBound <= ns.length, !item.range.isEmpty {
                    list.append(Candidate(hit:item,strength:60))
                }
            }
        }
        var hits = Self.resolve(text,list,mode,kinds,keep)
        if mode == .strict {
            // It fills what is open and completes half a name. A sure finding is never cut short by a guess.
            for w in Self.resolve(text,Self.wide(text),mode,kinds,keep) {
                let met = hits.filter { $0.range.overlaps(w.range) }
                if met.isEmpty { hits.append(w); continue }
                guard met.allSatisfy({ [.person,.organization].contains($0.kind) && w.range.lowerBound <= $0.range.lowerBound && $0.range.upperBound <= w.range.upperBound }),
                      met.contains(where:{ $0.range != w.range }) else { continue }
                hits.removeAll { met.contains($0) }
                hits.append(Hit(kind:met[0].kind,range:w.range))
            }
            hits.sort { $0.range.lowerBound < $1.range.lowerBound }
        }
        if reusable && hits.count <= 8192 {
            Self.resolved.change {
                guard $0.entries[digest] == nil else { return }
                while $0.queue.count >= 256 || $0.size + hits.count > 32768 {
                    $0.size -= $0.entries.removeValue(forKey:$0.queue.removeFirst())?.count ?? 0
                }
                $0.entries[digest] = hits; $0.queue.append(digest); $0.size += hits.count
            }
        }
        return hits
    }

    static func resolve(_ text:String,_ list:[Candidate],_ mode:ShieldMode,_ kinds:Set<ShieldKind>,_ keep:Set<String>) -> [Hit] {
        let ns = text as NSString, exclusions = protectedCode(text)
        let safe = Set(keep.map { $0.lowercased() })
        var used = IndexSet(), selected:[Hit] = []
        for c in list.sorted(by:{
            if $0.strength != $1.strength { return $0.strength > $1.strength }
            if $0.hit.range.count != $1.hit.range.count { return $0.hit.range.count > $1.hit.range.count }
            return $0.hit.range.lowerBound < $1.hit.range.lowerBound
        }) {
            let h = c.hit, range = h.range
            guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= ns.length,
                  !used.intersects(integersIn:range), !exclusions.intersects(integersIn:range),
                  Range(NSRange(range),in:text) != nil else { continue }
            let value = ns.substring(with:NSRange(range)).lowercased()
            if h.kind != .credential {
                if safe.contains(value) || mode == .off || mode == .custom && !kinds.contains(h.kind) { continue }
                if [.person,.organization].contains(h.kind), c.strength < 100, mode == .automatic,
                   !isPrivate(h,ns,value,c.strength) { continue }
            }
            used.insert(integersIn:range); selected.append(h)
        }
        return selected.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
}

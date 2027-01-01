import Foundation
import NaturalLanguage

struct ShieldFaker:Sendable {
    var language:String, shift:Int, mode:ShieldMode
    private func pick(_ choices:String) -> String { String(choices.split(separator:" ").randomElement() ?? "Linden") }
    private func digits(_ n:Int) -> String { String((0..<max(0,n)).map { _ in Character(String(Int.random(in:0...9))) }) }
    private func fit(_ raw:String,_ numbers:String) -> String {
        var it = numbers.makeIterator()
        return String(raw.map { $0.isNumber ? it.next() ?? "0" : $0 })
    }
    private func casing(_ raw:String,_ value:String) -> String {
        if raw.lowercased() == raw { return value.lowercased() }
        return raw.uppercased() == raw ? value.uppercased() : value
    }
    static func eastern(_ s:String) -> Bool {
        s.range(of:#"[\p{Han}\p{Hangul}\p{Kana}\p{Hiragana}]"#,options:.regularExpression) != nil
    }
    private func name(_ raw:String) -> String {
        let n = raw.split(separator:" ").count
        if Self.eastern(raw) {
            let groups:(String,String)
            if raw.range(of:"[가-힣]",options:.regularExpression) != nil { groups = ("윤 한 송 임 오 장 정 권 서 강","지안 하온 서우 유진 민서 은우 수현 연우 시온") }
            else if language == "ja" || raw.count == 4 { groups = ("三浦 青木 井上 西野 杉原 松井 桐谷 吉野","凪 葵 光 楓 玲 遥 晴空 海里 千景") }
            else if language == "zh-Hans" { groups = ("方 周 江 宋 沈 高 顾 苏 杨 罗","子安 云舒 晨 星宇 若初 之宁 明远 小禾") }
            else { groups = ("方 周 江 宋 沈 高 顧 蘇 楊 羅","子安 雲舒 晨 星宇 若初 之寧 明遠 小禾") }
            return String((pick(groups.0)+pick(groups.1)+"安").prefix(raw.count))
        }
        let pool:(String,String)
        switch language {
        case "fr": pool = ("Camille Lou Claude Sacha Alix André","Rivon Valmont Sylvain Lebrun Morel")
        case "de": pool = ("Kim Luca Toni Mika Robin Alex","Lindner Sommer Bergmann Winter Hain")
        case "pt","es","it": pool = ("Alex Cris Andrea Luca Ariel Dani","Soler Riva Verdi Silveira Prado Costa")
        case "nl": pool = ("Sam Bo Jip Robin Niek Dani","Veld Bosman Meijer Linden Visser")
        default:
            if raw.range(of:#"\p{Arabic}"#,options:.regularExpression) != nil { pool = ("نور سلام جود بيان نسيم صباح","الندى الشفق البستان الوادي النخيل") }
            else if raw.range(of:#"\p{Hebrew}"#,options:.regularExpression) != nil { pool = ("שחר גל רון נוי אור ים","אלון גבע רגב נבון כרמל ארז") }
            else { pool = ("Rowan Morgan Casey Taylor Jamie Sage Avery Cameron Quinn Arden Jordan Ellis Emery Riley Alex Jules","Bennett Reed Vale Harper Linden Parker Bell Rowan Lane Rivers Brooks Wells Hayes Wren Blake Hale") }
        }
        return casing(raw,(0..<n).map { pick($0 == 0 ? pool.0 : pool.1) }.joined(separator:" "))
    }
    private func phone(_ s:String) -> String {
        let d = s.filter(\.isNumber), n = d.count
        var value:String
        if d.hasPrefix("44") && n == 12 || d.hasPrefix("07") && n == 11 || d.hasPrefix("020") && n == 11 {
            value = (n == 12 ? "44" : "0") + (d.contains("770") || d.hasPrefix("07") || d.hasPrefix("447") ? "7700900" : "2079460") + digits(3)
        } else if d.hasPrefix("61") && n == 11 || d.hasPrefix("04") && n == 10 {
            value = (n == 11 ? "61" : "0") + "491570" + pick("006 007 008 009 010 011 012 013 014 015 016 017 018 019")
        } else if (n == 11 && d.first == "1") || (n == 10 && d.first != "0" && !s.hasPrefix("+")) {
            value = (n == 11 ? "1" : "") + pick("212 415 206 312 617 202 303 305 718 510") + "55501" + digits(2)
        } else {
            value = String(repeating:"0",count:max(2,n-4)) + digits(4)
        }
        return fit(s,value)
    }
    private func card(_ s:String) -> String {
        let n = s.filter(\.isNumber).count
        let start = "000000" + digits(n-7)
        return fit(s,(0...9).map { start+String($0) }.first(where:AIMask.luhn) ?? start)
    }
    private func date(_ s:String,_ birthday:Bool) -> String {
        let parts = s.split { !$0.isNumber }
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = TimeZone(secondsFromGMT:0) ?? .gmt
        if parts.count == 3, let a = Int(parts[0]), let b = Int(parts[1]), let c = Int(parts[2]) {
            let yearFirst = parts[0].count == 4
            let us = !yearFirst && (b > 12 || a <= 12 && language == "en" && s.contains("/"))
            let y = yearFirst ? a : c, m = us ? a : b, d = yearFirst ? c : us ? b : a
            if let from = cal.date(from:DateComponents(year:y,month:m,day:d)),
               let to = cal.date(byAdding:.day,value:birthday && mode == .automatic ? Int.random(in:1...27)-d : shift,to:from) {
                let yy = cal.component(.year,from:to), mm = cal.component(.month,from:to), dd = cal.component(.day,from:to)
                let numbers = yearFirst ? [yy,mm,dd] : us ? [mm,dd,yy] : [dd,mm,yy]
                var i = 0, active = false, out = ""
                for ch in s {
                    if ch.isNumber {
                        if !active, i < 3 { out += String(format:"%0*d",parts[i].count,numbers[i]); i += 1 }
                        active = true
                    } else { active = false; out.append(ch) }
                }
                return out
            }
        }
        let df = DateFormatter()
        df.locale = Locale(identifier:language); df.timeZone = cal.timeZone
        for f in ["MMMM d, yyyy","d MMMM yyyy","MMM d, yyyy","MMMM d","d MMMM"] {
            df.dateFormat = f
            if let date = df.date(from:s) {
                let days = birthday && mode == .automatic ? Int.random(in:1...27)-cal.component(.day,from:date) : shift
                if let new = cal.date(byAdding:.day,value:days,to:date) { return df.string(from:new) }
            }
        }
        return "2000-01-" + String(Int.random(in:10...28))
    }
    private func scramble(_ s:String) -> String {
        String(s.map { c in
            if c.isNumber { return "0123456789".randomElement() ?? "0" }
            if c.isLetter { return (c.isUppercase ? "ABCDEFGHIJKLMNOPQRSTUVWXYZ" : "abcdefghijklmnopqrstuvwxyz").randomElement() ?? "x" }
            return c
        })
    }
    func make(_ kind:ShieldKind,_ s:String,subnet:String? = nil) -> String {
        let id = UUID().uuidString.prefix(8).lowercased()
        switch kind {
        case .person: return name(s)
        case .project,.organization:
            if Self.eastern(s) {
                if s.range(of:"[가-힣]",options:.regularExpression) != nil { return pick("별 달 봄 빛")+pick("누리 바다 가람 마루") }
                return pick("星 月 森 青 竹 松")+pick("羽 海 泉 岸 谷 石")+(s.contains("公司") ? "公司" : "")
            }
            if s.range(of:#"\p{Arabic}|\p{Hebrew}"#,options:.regularExpression) != nil { return name(s) }
            return casing(s,pick("Briar Kestrel Amber Sable Nova Frost Fern")+pick("vale wing crest ridge port")+((kind == .organization) ? " "+pick("Works Studio Labs Atelier") : ""))
        case .email: return "mail\(id)@fern\(digits(4)).example"
        case .phone: return phone(s)
        case .card: return card(s)
        case .bank:
            var value = Array(scramble(s)), index = 0
            for i in value.indices where value[i].isLetter || value[i].isNumber {
                if index < 2 { value[i] = "X" }
                else if index < 8 { value[i] = value[i].isLetter ? "X" : "0" }
                index += 1
            }
            return String(value)
        case .identity:
            for _ in 0..<64 {
                var value = scramble(s)
                let n = s.filter(\.isNumber).count
                if n == 9 && s.count == 11 { value = fit(s,"000"+digits(6)) }
                if s.count == 10, n == 9, s.first?.isLetter == true, s.dropFirst().first.map({ "1289".contains($0) }) == true {
                    value = fit(value,String(s.dropFirst().prefix(1))+digits(8))
                }
                if s.count == 18, s.last?.isLetter == true { value = String(value.dropLast())+"X" }
                if !ShieldIdentity.valid(value) && !ShieldIdentity.valid(value,label:"bsn") && !ShieldIdentity.valid(value,label:"זהות") { return value }
            }
            return fit(s,String(repeating:"0",count:s.count))
        case .host: return "node-\(id).example"
        case .ip:
            if s.contains(":") { return "2001:db8:\(id.prefix(4))::\(id.suffix(4))" }
            return (subnet ?? pick("192.0.2 198.51.100 203.0.113")) + "." + String(Int.random(in:1...254))
        case .device:
            if UUID(uuidString:s) != nil { return casing(s,UUID().uuidString) }
            if s.count == 17 && (s.contains(":") || s.contains("-")) {
                return casing(s,(["02"]+(0..<5).map { _ in String(format:"%02X",Int.random(in:0...255)) }).joined(separator:s.contains(":") ? ":" : "-"))
            }
            return scramble(s)
        case .credential:
            if s.hasPrefix("-----BEGIN") { return "-----BEGIN PRIVATE KEY----- INVALID\(id) -----END PRIVATE KEY-----" }
            let prefix = ["sk-proj-","sk-","sk_","pk_live_","rk_live_","AIza","AKIA","ASIA","ghp_","github_pat_","glpat-","xoxb-","eyJ","hf_","ya29.","nbx-","GOCSPX-"].first(where:s.hasPrefix) ?? ""
            let tail = s.dropFirst(prefix.count)
            return prefix + "INVALID".prefix(min(7,tail.count/2)) + scramble(String(tail.dropFirst(min(7,tail.count/2))))
        case .birthday,.date: return date(s,kind == .birthday)
        case .coordinates:
            return s.components(separatedBy:CharacterSet(charactersIn:",，; ")).compactMap { part in
                Double(part).map { String(format:"%.2f",$0+Double.random(in:-0.04...0.04)) }
            }.joined(separator:", ")
        case .address:
            let n = String(Int.random(in:10...998))
            if s.contains("號") { return "杉霧市晴\(pick("光 川 月"))路\(n)號" }
            if s.contains("号") { return language == "ja" ? "青森野区森町2丁目\(n)番1号" : "晴杉市月泉路\(n)号" }
            if s.contains("로") { return "별솔시 새봄로 \(n)" }
            if s.contains("شارع") { return "شارع السحاب \(n)" }
            if s.range(of:#"\p{Hebrew}"#,options:.regularExpression) != nil { return "גבעת הרוח \(n)" }
            if s.contains("straße") { return "Himmeltalstraße \(n)" }
            if s.contains("straat") { return "Sterrenveerstraat \(n)" }
            if s.contains(" rue ") { return "\(n) rue des Brumelles" }
            if s.first?.isNumber == false { return "\(s.split(separator:" ").first ?? "Via") Solverde \(n)" }
            return "\(n) \(pick("Mossvale Fernmere Mistbriar")) \(s.split(separator:" ").last ?? "Road")"
        case .custom,.health: return scramble(s)
        }
    }
}

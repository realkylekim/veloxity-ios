import Foundation

enum AIMask {
    static let rules:[(String,NSRegularExpression)] = [
        ("key",#"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|\z)"#),
        ("password",#"(?i)(?:password|passcode|passwd|pwd|密碼|密码|口令|パスワード|비밀번호|암호|mot de passe|passwort|contraseña|senha|wachtwoord|كلمة المرور|סיסמה|סיסמא)\s*["']?(?:\s*[:=：]\s*|\s+(?:is|was|es|est|ist|è|é)\s+|\s*(?:是|為|为|は|는|은)\s*|\s+(?!(?:is|was|for|of|to|and|or|on|in|at|the|that|this|from|with|when|if|manager|field)(?![\p{L}\p{N}])))(?:"([^"]+)"|'([^']+)'|([^\s,;"'{}\\]+))"#),
        ("key",#"(?i)(?:bearer\s+|(?:api[_ -]?key|access[_ -]?token|client[_ -]?secret|authorization|refresh[_ -]?token)["']?\s*[:=]\s*["']?(?:bearer\s+|basic\s+)?)([a-z0-9+_./=~\-]{4,})"#),
        ("key",#"(?<![A-Za-z0-9])(?:sk[-_]|pk_live_|rk_live_|AIza|AKIA|ASIA|gh[pousr]_|github_pat_|glpat-|xox[baprs]-|eyJ|hf_|ya29\.|nbx-|GOCSPX-)[A-Za-z0-9_.+/\-=]{6,}"#),
        ("key",#"(?i)(?:cookie|set-cookie)\s*[:=]\s*([^\r\n"]+)"#),
        ("key",#"(?i)[a-z][a-z0-9+.-]*://[^\s/@:]+:([^\s/@]+)@"#),
        ("key",#"(?i)(?:secret|token|sessionid|api[_-]?key)["']?\s*[:=]\s*["']?([^"'\s,;}]+)"#),
        ("token",#"[A-Za-z0-9_+/\-=]{24,}"#)
    ].map { ($0.0,try! NSRegularExpression(pattern:$0.1)) }

    static func luhn(_ raw:String) -> Bool {
        let digits = raw.compactMap(\.wholeNumberValue)
        guard (13...19).contains(digits.count) else { return false }
        return digits.reversed().enumerated().reduce(0) { sum,p in
            let n = p.offset % 2 == 0 ? p.element : 2 * p.element
            return sum + (n > 9 ? n-9 : n)
        } % 10 == 0
    }
    static func iban(_ raw:String) -> Bool {
        let clean = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        guard (15...34).contains(clean.count) else { return false }
        var n = 0
        for byte in (clean.dropFirst(4) + clean.prefix(4)).utf8 {
            switch byte {
            case 48...57: n = (n * 10 + Int(byte)-48) % 97
            case 65...90: n = (n * 100 + Int(byte)-55) % 97
            default: return false
            }
        }
        return n == 1
    }
    static func random(_ s:String) -> Bool {
        // The name of a tool or a file is long as well, but written in one kind of letter.
        guard s.contains(where:\.isNumber) || s.contains(where:\.isUppercase) && s.contains(where:\.isLowercase) else { return false }
        let length = Double(s.utf8.count)
        var histogram = [UInt8:Int]()
        for byte in s.utf8 { histogram[byte,default:0] += 1 }
        return histogram.values.reduce(0.0) { sum,k in
            let p = Double(k)/length
            return sum - p * log2(p)
        } >= 3.75
    }
    static func containsCredential(_ s:String) -> Bool {
        for (name,pattern) in rules where ["password","key","token"].contains(name) {
            for match in pattern.matches(in:s,range:NSRange(s.startIndex...,in:s)) {
                if name != "token" || random((s as NSString).substring(with:match.range)) { return true }
            }
        }
        return false
    }
}

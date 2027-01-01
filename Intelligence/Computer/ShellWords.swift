import Foundation

/// Looks at a command the way a shell would split it, to see what kind of effect it can have. The model also says what it
/// expects; the graver of the two counts. This decides who is asked, never what a Dot does.
enum ShellWords {
    enum Effect:Int,Comparable,Sendable {
        case looks, changes, sends, destroys
        static func < (a:Self,b:Self) -> Bool { a.rawValue < b.rawValue }
        init?(word:String?) { switch word { case "looks": self = .looks; case "changes": self = .changes; case "sends": self = .sends; case "destroys": self = .destroys; default: return nil } }
    }
    static func quote(_ text:String) -> String { "'" + text.replacingOccurrences(of:"'",with:"'\\''") + "'" }

    static func effect(_ command:String) -> Effect {
        var worst = Effect.looks
        for part in parts(command) { worst = max(worst,effect(part)) }
        // Whatever hides another command inside is not judged as harmless.
        if command.contains("$(") || command.contains("`") { worst = max(worst,.changes) }
        return worst
    }
    private static let quiet:Set<String> = ["ls","cat","head","tail","less","more","grep","egrep","rg","find","wc","sort","uniq","cut","tr","pwd","cd","echo","printf","date","whoami","id","uname","hostname","uptime","df","du","free","ps","top","which","type","file","stat","env","printenv","diff","cmp","tree","test","[","true","false","sleep","basename","dirname","realpath","readlink","md5sum","sha256sum","shasum","jq","awk","sed","xxd","od","strings","lsof","netstat","ss","ifconfig","ip","ping","nproc","lscpu","lsblk","sw_vers","history","man","seq","column","dir","where","ver","systeminfo","tasklist","ipconfig"]
    private static let grave:Set<String> = ["rm","rmdir","shred","dd","mkfs","fdisk","parted","wipefs","shutdown","reboot","halt","poweroff","kill","killall","pkill","launchctl","systemctl","service","passwd","chpasswd","useradd","userdel","usermod","adduser","deluser","visudo","crontab","iptables","nft","ufw","diskutil","csrutil","format","del","erase","rd","reg","sudoedit","truncate","dscl","security","net","icacls","diskpart","taskkill","remove-item","stop-computer","restart-computer"]
    private static let outward:Set<String> = ["ssh","scp","sftp","rsync","ftp","nc","ncat","socat","telnet","mail","sendmail","mutt","msmtp","aws","gcloud","az","gh","rclone","twine"]
    private static let wrappers:Set<String> = ["sudo","doas","env","nohup","time","nice","exec","command","xargs","busybox","then","do","else","!","if","while","{","("]

    private static func effect(_ words:[String]) -> Effect {
        var words = words[...], worst = Effect.looks
        while let first = words.first {
            if first.contains("="), !first.hasPrefix("="), first.first?.isLetter == true || first.first == "_" { words = words.dropFirst(); continue }
            let name = (first as NSString).lastPathComponent.lowercased()
            guard wrappers.contains(name) else { break }
            if name == "sudo" || name == "doas" { worst = .destroys }
            words = words.dropFirst()
            while words.first?.hasPrefix("-") == true { words = words.dropFirst() }
        }
        guard let first = words.first else { return worst }
        let name = (first as NSString).lastPathComponent.lowercased(), rest = Array(words.dropFirst())
        var own:Effect = quiet.contains(name) ? .looks : grave.contains(name) || name.hasPrefix("mkfs") ? .destroys : outward.contains(name) ? .sends : .changes
        switch name {
        case "find": if rest.contains("-delete") || rest.contains(where:{ $0.hasPrefix("-exec") || $0.hasPrefix("-ok") }) { own = .destroys }
        case "sed": if rest.contains(where:{ $0.hasPrefix("-i") || $0 == "--in-place" }) { own = .changes }
        case "git":
            let verb = rest.first { !$0.hasPrefix("-") } ?? ""
            if ["status","log","diff","show","branch","blame","remote","rev-parse","ls-files"].contains(verb) { own = .looks }
            if ["push","send-email"].contains(verb) { own = .sends }
            if verb == "clean" || (verb == "reset" && rest.contains("--hard")) { own = .destroys }
        case "curl","wget","http","https":
            let posts = rest.contains { ["-d","-F","-T","--data","--form","--upload-file","--json","--post-data","--post-file","--body-data"].contains($0) || $0.hasPrefix("--data-") || $0.hasPrefix("--post-") || $0.hasPrefix("-d") }
            let verb = zip(rest,rest.dropFirst()).first { $0.0 == "-X" || $0.0 == "--request" || $0.0 == "--method" }?.1.uppercased()
            // An address put together from something else can carry it away.
            let carries = rest.contains { $0.contains("$") || $0.contains("`") }
            own = posts || carries || (verb != nil && verb != "GET" && verb != "HEAD") ? .sends : .changes
        case "npm","yarn","pnpm","cargo","docker","podman": if rest.first == "publish" || rest.first == "push" { own = .sends }
        case "mv","cp": own = .changes
        case "sh","bash","zsh","ash","dash","eval","powershell","pwsh","cmd":
            if let at = rest.firstIndex(where:{ $0 == "-c" || $0.lowercased() == "/c" || $0.lowercased() == "-command" }), rest.indices.contains(at + 1) { own = max(.changes,effect(rest[(at + 1)...].joined(separator:" "))) }
            else if name == "eval" { own = max(.changes,effect(rest.joined(separator:" "))) }
        default: break
        }
        // Written over, not only added to.
        if own == .looks, rest.contains(where:{ $0.contains(">") && !$0.contains("/dev/null") && !$0.hasSuffix(">&1") && !$0.hasSuffix(">&2") }) { own = .changes }
        return max(worst,own)
    }
    /// Commands between ; | & && || and line ends, each split into words with the quotes taken off.
    static func parts(_ text:String) -> [[String]] {
        var all = [[String]](), words = [String](), word = "", open = false, quote:Character?, skips = false
        let letters = Array(text)
        func close() { if open { words.append(word) }; word = ""; open = false }
        func end() { close(); if !words.isEmpty { all.append(words) }; words = [] }
        var at = 0
        while at < letters.count {
            let c = letters[at]
            defer { at += 1 }
            if skips { word.append(c); open = true; skips = false; continue }
            if let mark = quote {
                if c == mark { quote = nil } else if c == "\\", mark == "\"" { skips = true } else { word.append(c) }
                continue
            }
            switch c {
            case "\\": skips = true
            case "'","\"": quote = c; open = true
            case " ","\t": close()
            case ";","\n","|","(",")": end()
            case "&":
                // 2>&1 is not the end of a command.
                if word.hasSuffix(">") || (at + 1 < letters.count && letters[at + 1] == ">") { word.append(c); open = true } else { end() }
            case ">":
                if open, !word.allSatisfy({ $0.isNumber || $0 == ">" || $0 == "&" }) { close() }
                word.append(c); open = true
            case "<": close(); word.append(c); open = true
            default:
                if word.hasSuffix(">"), !word.contains("&") { word.append(c) } else { word.append(c) }
                open = true
            }
        }
        end()
        return all
    }
}

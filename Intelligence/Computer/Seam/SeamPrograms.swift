import Foundation

/// A program that a computer offers, with the name and the picture it brings itself.
struct SeamProgram:Identifiable,Equatable,Sendable {
    /// What people look for, made from the many categories programs give themselves.
    enum Group:String,CaseIterable,Sendable { case office, internet, media, making, code, games, files, system, other }
    let id:String
    var name = "", kind = "", about = "", icon:Data?
    var iconName = "", program = "", types:[String] = [], groups:[String] = []
    /// The picture is only a shape and takes the color of the text.
    var shape = false, opens = false
    var classes:Set<String> = [], group = Group.other

    init(id:String) { self.id = id }
    init?(_ value:DotValue) {
        let id = value["id"].string
        guard !id.isEmpty else { return nil }
        self.id = id
        name = value["name"].string.isEmpty ? id : value["name"].string
        kind = value["kind"].string; about = value["about"].string; shape = value["shape"].isOn; opens = value["opens"].isOn
        iconName = value["icon"].string; program = value["program"].string
        types = value["types"].strings; groups = value["groups"].strings
        let png = value["png"].string
        if !png.isEmpty, png.utf8.count <= 2_800_000 { icon = Data(base64Encoded:png).flatMap { $0.isEmpty ? nil : $0 } }
        let last = id.split(separator:".").last.map(String.init) ?? id
        // A program that only starts another one says so by its class.
        classes = Set((value["class"].string.isEmpty ? [program,id,last] : [value["class"].string]).filter { !$0.isEmpty }.map { $0.lowercased() })
        group = Self.group(groups)
    }
    static func group(_ names:[String]) -> Group {
        let all = Set(names)
        func has(_ some:String...) -> Bool { !all.isDisjoint(with:some) }
        if has("FileManager","FileTools","Archiving") { return .files }
        if has("Game") { return .games }
        if has("Development","IDE") { return .code }
        if has("Office","TextEditor","WordProcessor","Spreadsheet","Presentation","Viewer") { return .office }
        if has("Network","WebBrowser","Email","Chat") { return .internet }
        if has("AudioVideo","Audio","Video","Player") { return .media }
        if has("Graphics","Photography") { return .making }
        if has("System","Settings","Monitor","TerminalEmulator") { return .system }
        return .other
    }
    /// How well it fits what somebody typed. Nothing when it does not.
    func fits(_ text:String) -> Int? {
        let words = text.split(separator:" ").map(String.init)
        guard !words.isEmpty else { return 0 }
        var sum = 0
        for word in words {
            let options:String.CompareOptions = [.caseInsensitive,.diacriticInsensitive,.widthInsensitive]
            if name.range(of:word,options:options.union(.anchored)) != nil { sum += 0 } else if name.range(of:word,options:options) != nil { sum += 1 }
            else if kind.range(of:word,options:options) != nil || id.range(of:word,options:options) != nil { sum += 2 } else if about.range(of:word,options:options) != nil { sum += 3 } else { return nil }
        }
        return sum
    }
    static func search(_ all:[SeamProgram],_ text:String) -> [SeamProgram] {
        all.compactMap { one in one.fits(text).map { (one,$0) } }.sorted { ($0.1,$0.0.name.lowercased()) < ($1.1,$1.0.name.lowercased()) }.map(\.0)
    }
    /// The one a window belongs to.
    static func of(_ window:SeamInfo,in all:[SeamProgram]) -> SeamProgram? { let name = window.program.lowercased(); return name.isEmpty ? nil : all.first { $0.classes.contains(name) } ?? all.first { $0.classes.contains(name.split(separator:".").last.map(String.init) ?? name) } }
}

/// What the person keeps at hand on one computer: what they pinned, and what they opened last.
struct SeamShelf:Codable,Equatable,Sendable {
    var pinned:[String]?, loved:[String] = [], recent:[String] = []
    private static func key(_ id:UUID) -> String { "computer.shelf." + id.uuidString }
    static func load(_ id:UUID,_ store:UserDefaults = .standard) -> SeamShelf { store.data(forKey:key(id)).flatMap { try? JSONDecoder().decode(SeamShelf.self,from:$0) } ?? SeamShelf() }
    func save(_ id:UUID,_ store:UserDefaults = .standard) { store.set(try? JSONEncoder().encode(self),forKey:Self.key(id)) }
    static func forget(_ id:UUID) { UserDefaults.standard.removeObject(forKey:key(id)) }
    mutating func opened(_ id:String) { recent.removeAll { $0 == id }; recent.insert(id,at:0); recent = Array(recent.prefix(8)) }
    /// Before anybody has chosen, the first few that everybody needs are there.
    func row(_ all:[SeamProgram]) -> [SeamProgram] { (pinned ?? ["pcmanfm","dot-terminal","org.xfce.mousepad","explorer.exe","notepad.exe","powershell.exe"]).compactMap { id in all.first { $0.id == id } } }
    mutating func pin(_ id:String,_ on:Bool,_ all:[SeamProgram]) { var now = pinned ?? row(all).map(\.id); now.removeAll { $0 == id }; if on { now.append(id) }; pinned = now }
    mutating func love(_ id:String,_ on:Bool) { loved.removeAll { $0 == id }; if on { loved.append(id) } }
}

enum SeamText {
    /// As Linux writes it: zh_TW, pt_BR, de.
    static var language:String {
        let parts = Locale(identifier:Bundle.main.preferredLocalizations.first ?? "en").language
        let code = parts.languageCode?.identifier ?? "en"
        if code == "zh" { return parts.script?.identifier == "Hant" ? "zh_TW" : "zh_CN" }
        return parts.region.map { code + "_" + $0.identifier } ?? code
    }
    static func name(_ group:SeamProgram.Group) -> String {
        let key = switch group { case .office: "Writing and office"; case .internet: "Internet"; case .media: "Sound and video"; case .making: "Pictures"; case .code: "Coding"; case .games: "Games"; case .files: "Files"; case .system: "System"; case .other: "Other" }
        return L10n.string(key,table:.computer)
    }
}

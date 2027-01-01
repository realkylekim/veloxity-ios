import UIKit

/// Which way copied things may go between this device and a computer. The pasteboard of the device is only ever read when
/// the person pastes, never by itself.
enum ClipWay:String,CaseIterable {
    case auto, manual, there, back, off
    static let key = "computer.clip"
    static var chosen:ClipWay { get { UserDefaults.standard.string(forKey:key).flatMap(ClipWay.init) ?? .auto } set { UserDefaults.standard.set(newValue.rawValue,forKey:key) } }
    var title:String { switch self { case .auto: "Both ways"; case .manual: "Only when I ask"; case .there: "Only to the computer"; case .back: "Only to this device"; case .off: "Never" } }
    var note:String { switch self {
        case .auto: "Pasting takes along what was copied here, and what is copied there can be pasted here."
        case .manual: "Nothing goes across until you choose Paste or a copied text in the search."
        case .there: "What is copied on the computer stays there."
        case .back: "What was copied here stays here."
        case .off: "Copied text never leaves the place where it was copied."
    } }
    /// Pasting on the computer brings along what was copied here.
    var brings:Bool { self == .auto || self == .there }
    /// What is copied there lands here by itself.
    var keeps:Bool { self == .auto || self == .back }
    /// The person may still send something over by hand.
    var sends:Bool { self == .auto || self == .there || self == .manual }
}

/// What was copied on computers since the app was opened, to use again, also on another one. It is only in memory: nothing of
/// it is written down, unless somebody pins it.
@MainActor final class ClipShelf {
    static let shared = ClipShelf()
    struct One:Equatable { let text:String; var pinned = false }
    private static let key = "computer.clip.pinned"
    private(set) var all:[One]
    init() { all = (UserDefaults.standard.stringArray(forKey:Self.key) ?? []).map { One(text:$0,pinned:true) } }
    func add(_ text:String) {
        guard !Self.secret(text), text.count < 100_000 else { return }
        let pinned = all.first { $0.text == text }?.pinned ?? false
        all.removeAll { $0.text == text }; all.insert(One(text:text,pinned:pinned),at:0)
        while all.filter({ !$0.pinned }).count > 20, let old = all.lastIndex(where:{ !$0.pinned }) { all.remove(at:old) }
    }
    func pin(_ text:String,_ on:Bool) { if let at = all.firstIndex(where:{ $0.text == text }) { all[at].pinned = on; UserDefaults.standard.set(all.filter(\.pinned).map(\.text),forKey:Self.key) } }
    /// A code that was sent, a key or something that looks like a password is not kept to be offered again.
    nonisolated static func secret(_ text:String) -> Bool {
        let one = text.trimmingCharacters(in:.whitespacesAndNewlines)
        if one.isEmpty || one.contains("PRIVATE KEY") { return true }
        guard !one.contains(where:\.isWhitespace) else { return false }
        if (4...8).contains(one.count), one.allSatisfy(\.isNumber) { return true }
        for start in ["sk-","ghp_","gho_","github_pat_","xoxb-","xoxp-","AKIA","eyJ"] where one.hasPrefix(start) { return true }
        guard (8...64).contains(one.count), !one.contains("/"), !one.contains("."), !one.contains("@") else { return false }
        // Large and small letters, a number and a sign, all in one word.
        return one.contains(where:\.isUppercase) && one.contains(where:\.isLowercase) && one.contains(where:\.isNumber) && one.contains { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "-" }
    }
}

extension ComputerPanel {
    /// For the panel: which way, and nothing else.
    func clipParts() -> HelmPart {
        let now = ClipWay.chosen
        return .chips(say("Copy and paste"),ClipWay.allCases.map { way in HelmItem(title:say(way.title),icon:nil,on:way == now,closes:false) { [weak self] in ClipWay.chosen = way; self?.news.show(self?.say(way.note) ?? "",stays:false); self?.helm.show(.panel) } })
    }
    func clipDeeds(_ session:ComputerSession) -> [PaletteDeed] {
        guard ClipWay.chosen.sends, let screen = session.screen else { return [] }
        return ClipShelf.shared.all.prefix(12).map { one in
            PaletteDeed(id:"typed.clip.\(one.text.hashValue)",group:say("Copied"),title:String(one.text.prefix(80)).replacingOccurrences(of:"\n",with:" "),detail:one.pinned ? say("Pinned") : "",icon:one.pinned ? "pin" : "doc.on.clipboard") { [weak self] in self?.paste(one.text,screen) }
        }
    }
}

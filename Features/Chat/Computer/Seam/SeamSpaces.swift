import UIKit

/// One desktop of a computer. Programs are not started or ended by it, it only says what is seen together and where it lies.
struct SeamSpace:Codable,Equatable,Identifiable {
    var id = UUID(), name = "", paper = 0
}
/// Where a window was, kept as shares of the room, so that it still fits when the room is another one.
struct SeamPlace:Codable,Equatable {
    var kind:String, share:[Double]
    private static let names:[(SeamPlan.Spot,String)] = [(.large,"large"),(.full,"full"),(.left,"left"),(.right,"right"),(.top,"top"),(.bottom,"bottom"),(.topLeft,"topLeft"),(.topRight,"topRight"),(.bottomLeft,"bottomLeft"),(.bottomRight,"bottomRight")]
    init(_ spot:SeamPlan.Spot,_ room:CGRect) {
        if case .free(let one) = spot, room.width > 0, room.height > 0 { kind = "free"; share = [(one.minX - room.minX) / room.width,(one.minY - room.minY) / room.height,one.width / room.width,one.height / room.height] }
        else { kind = Self.names.first { $0.0 == spot }?.1 ?? "large"; share = [] }
    }
    func spot(_ room:CGRect) -> SeamPlan.Spot {
        guard kind == "free", share.count == 4 else { return Self.names.first { $0.1 == kind }?.0 ?? .large }
        return .free(CGRect(x:room.minX + share[0] * room.width,y:room.minY + share[1] * room.height,width:share[2] * room.width,height:share[3] * room.height))
    }
}
/// The desktops of one computer, and how everything lay on them. A phone that is folded or turned, a window that is made small
/// and another display each have their own arrangement, so that none of them spoils the others.
struct SeamSpaces:Codable,Equatable {
    var all = [SeamSpace()], current = 0
    /// Programs that are on every desktop.
    var everywhere:Set<String> = []
    /// By the kind of room, and in it by window.
    var places:[String:[String:SeamPlace]] = [:]
    /// Which desktop a window was on, by the same names.
    var homes:[String:UUID] = [:]
    /// What was open, the lowest first, for the next time this computer starts.
    var open:[String] = []

    var now:SeamSpace { all[min(max(0,current),all.count - 1)] }
    @MainActor func title(_ at:Int) -> String { all[at].name.isEmpty ? ComputerAgent.say("Desktop %lld",at + 1) : all[at].name }
    /// The name of a window that is the same tomorrow: its program, and which of its windows it is.
    static func key(_ program:String,_ count:Int) -> String { count == 0 ? program : program + "#\(count)" }
    static func room(_ plan:SeamPlan) -> String { plan.fold.map { $0.height > $0.width ? "book" : "laptop" } ?? (plan.stacks ? "tall" : plan.narrow ? "flat" : plan.room.width < 1000 ? "wide" : "desk") }

    mutating func add() -> SeamSpace { let one = SeamSpace(paper:(all.map(\.paper).max() ?? 0) + 1); all.append(one); return one }
    mutating func copy(_ at:Int) { var one = all[at]; one.id = UUID(); if !one.name.isEmpty { one.name += " 2" }; all.insert(one,at:at + 1); if current > at { current += 1 } }
    /// The windows of a desktop that is taken away go to the one before it.
    mutating func remove(_ at:Int) -> UUID? {
        guard all.count > 1, all.indices.contains(at) else { return nil }
        let gone = all.remove(at:at).id, to = all[max(0,at - 1)].id
        for (key,home) in homes where home == gone { homes[key] = to }
        if current >= at, current > 0 { current -= 1 }
        return to
    }
    mutating func move(_ from:Int,_ to:Int) { let now = now.id; let one = all.remove(at:from); all.insert(one,at:min(max(0,to),all.count)); current = all.firstIndex { $0.id == now } ?? 0 }

    private static func name(_ computer:UUID) -> String { "computer.spaces." + computer.uuidString }
    static func load(_ computer:UUID,_ store:UserDefaults = .standard) -> SeamSpaces {
        guard let data = store.data(forKey:name(computer)), var kept = try? JSONDecoder().decode(SeamSpaces.self,from:data), !kept.all.isEmpty else { return SeamSpaces() }
        kept.current = min(max(0,kept.current),kept.all.count - 1); return kept
    }
    func save(_ computer:UUID,_ store:UserDefaults = .standard) { if let data = try? JSONEncoder().encode(self) { store.set(data,forKey:Self.name(computer)) } }
}

/// The ground the windows lie on. It is painted once for its size and then only shown, and it gives the glass something to bend.
final class SeamPaper:UIView {
    private static let tones:[[UIColor]] = [
        [UIColor(red:0.13,green:0.14,blue:0.16,alpha:1),UIColor(red:0.26,green:0.23,blue:0.22,alpha:1),UIColor(red:0.09,green:0.10,blue:0.12,alpha:1)],
        [UIColor(red:0.09,green:0.17,blue:0.18,alpha:1),UIColor(red:0.20,green:0.33,blue:0.31,alpha:1),UIColor(red:0.07,green:0.11,blue:0.13,alpha:1)],
        [UIColor(red:0.20,green:0.13,blue:0.12,alpha:1),UIColor(red:0.42,green:0.24,blue:0.18,alpha:1),UIColor(red:0.11,green:0.09,blue:0.10,alpha:1)],
        [UIColor(red:0.12,green:0.14,blue:0.22,alpha:1),UIColor(red:0.24,green:0.28,blue:0.42,alpha:1),UIColor(red:0.08,green:0.09,blue:0.14,alpha:1)],
        [UIColor(red:0.17,green:0.17,blue:0.12,alpha:1),UIColor(red:0.35,green:0.33,blue:0.21,alpha:1),UIColor(red:0.10,green:0.10,blue:0.08,alpha:1)]]
    static var count:Int { tones.count }
    private let base = CAGradientLayer(), light = CAGradientLayer()
    var tone = 0 { didSet { if tone != oldValue { dress() } } }
    init() {
        super.init(frame:.zero); isUserInteractionEnabled = false; clipsToBounds = true
        base.startPoint = CGPoint(x:0,y:0); base.endPoint = CGPoint(x:1,y:1); light.type = .radial; light.startPoint = CGPoint(x:0.5,y:0.5); light.endPoint = CGPoint(x:1,y:1)
        layer.addSublayer(base); layer.addSublayer(light); dress()
    }
    required init?(coder:NSCoder) { fatalError() }
    private func dress() { let one = Self.tones[abs(tone) % Self.tones.count]; base.colors = [one[0].cgColor,one[2].cgColor]; light.colors = [one[1].cgColor,one[1].withAlphaComponent(0).cgColor] }
    override func layoutSubviews() { super.layoutSubviews(); CATransaction.begin(); CATransaction.setDisableActions(true); base.frame = bounds; light.frame = CGRect(x:bounds.width * -0.1,y:bounds.height * -0.71,width:bounds.width * 1.6,height:bounds.height * 1.66); CATransaction.commit() }
}

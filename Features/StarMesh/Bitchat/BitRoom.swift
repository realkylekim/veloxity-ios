import Foundation
import Observation

/// Bitchat as the app sees it. It is kept in memory only, as the original does.
@MainActor @Observable final class BitRoom {
    private(set) var running = false
    private(set) var port = MeshPortState.off
    private(set) var peers:[BitPeer] = []
    private(set) var lines:[BitLine] = []
    private(set) var whispers:[String:[BitLine]] = [:]
    private(set) var unread:[String:Int] = [:]
    /// The names of people who have gone, for what they said before.
    private(set) var names:[String:String] = [:]
    var open:String? { didSet { if let open { see(open) } } }
    static let hall = "#mesh"
    @ObservationIgnored private var mesh:BitMesh?
    @ObservationIgnored private var radio:BitPort?
    @ObservationIgnored private var listening:Task<Void,Never>?
    @ObservationIgnored private let vault:any MeshVault
    init(_ vault:any MeshVault) { self.vault = vault }
    var me:String { BitSelf(vault).id.hex }

    func turn(_ on:Bool,name:String,relay:Bool,radio live:Bool = true) {
        if on, let mesh { Task { await mesh.set(name:name,relay:relay) }; return }
        guard on != running else { return }
        running = on
        guard on else {
            let mesh = mesh; Task { await mesh?.stop() }
            radio?.stop(); radio = nil; self.mesh = nil; listening?.cancel(); listening = nil; peers = []; port = .off; return
        }
        let made = BitMesh(BitSelf(vault),name:name,relay:relay); mesh = made
        listening = Task { [weak self] in for await event in made.events { self?.take(event) } }
        Task { await made.start() }
        guard live else { return }
        let port = BitPort(made) { [weak self] state in Task { @MainActor in self?.port = state } }
        radio = port; port.start()
    }
    /// For tests, which have no radio.
    func attach(_ link:any BitLink) async { await mesh?.attach(link) }
    func take(_ data:Data,_ link:UUID,whole:Bool) async { await mesh?.take(data,from:link,whole:whole) }
    /// New keys, and nothing left of what was said.
    func forget() { let was = running; turn(false,name:"",relay:false); BitSelf.forget(vault); lines = []; whispers = [:]; unread = [:]; names = [:]; _ = was }

    private func take(_ event:BitMesh.Event) {
        switch event {
        case .peers(let all): peers = all; for one in all { names[one.id] = one.name }
        case .said(let line):
            lines.append(line); lines.sort { $0.at < $1.at }; if lines.count > 500 { lines.removeFirst() }
            if line.from != nil, open != Self.hall { unread[Self.hall,default:0] += 1 }
        case .whispered(let who,let line):
            guard whispers[who]?.contains(where:{ $0.id == line.id }) != true else { return }
            whispers[who,default:[]].append(line); if whispers[who]!.count > 500 { whispers[who]!.removeFirst() }
            if line.from != nil { if open == who { Task { await mesh?.read([line.id],by:who) } } else { unread[who,default:0] += 1 } }
        case .fate(let mark,let fate): for who in whispers.keys { if let at = whispers[who]!.lastIndex(where:{ $0.id == mark }), whispers[who]![at].fate.rawValue < fate.rawValue { whispers[who]![at].fate = fate } }
        }
    }
    private func see(_ id:String) {
        let many = unread.removeValue(forKey:id) ?? 0
        guard id != Self.hall, many > 0, let marks = whispers[id]?.filter({ $0.from != nil }).suffix(many).map(\.id) else { return }
        Task { await mesh?.read(marks,by:id) }
    }
    func say(_ text:String,in id:String) { let text = text.trimmingCharacters(in:.whitespacesAndNewlines); guard !text.isEmpty else { return }; Task { if id == Self.hall { await mesh?.say(text) } else { await mesh?.whisper(text,to:id) } } }
    func title(_ id:String) -> String { names[id] ?? String(id.prefix(8)) }
    func digits(_ id:String) async -> String? { await mesh?.digits(id) }
}

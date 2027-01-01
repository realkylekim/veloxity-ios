import Foundation
import Observation

/// Entries for other blockchains, signed elsewhere. This device never holds those keys and never signs for them; it only
/// hands on what the owner has put here and confirmed, as soon as there is internet, their own or that of StarMesh.
@MainActor @Observable final class ChainBridge {
    enum Kind:String,Codable,CaseIterable,Sendable { case ethereum, bitcoin }
    struct Item:Codable,Identifiable,Equatable,Sendable {
        enum State:Codable,Equatable,Sendable { case waiting, sending, taken(String), refused(String) }
        var id = UUID()
        let kind:Kind, raw:String, node:URL, made:Date
        var state = State.waiting
    }
    typealias Ask = @Sendable (URLRequest) async throws -> Data
    private(set) var items:[Item] = []
    @ObservationIgnored private let file:URL
    @ObservationIgnored private let ask:Ask
    @ObservationIgnored private var busy = false
    init(_ home:URL,ask:@escaping Ask) {
        file = home.appending(path:"bridge"); self.ask = ask
        items = ((try? Data(contentsOf:file)).flatMap { MeshCode.open([Item].self,$0) } ?? []).map { var i = $0; if i.state == .sending { i.state = .waiting }; return i }
    }
    private func keep() { try? MeshCode.pack(items).write(to:file,options:[.atomic,.completeFileProtection]) }
    /// Hex, as every wallet that can sign without a network gives it out.
    static func clean(_ text:String,_ kind:Kind) -> String? {
        var text = text.filter { !$0.isWhitespace }.lowercased(); if text.hasPrefix("0x") { text.removeFirst(2) }
        guard let data = Data(hex:text), (60...400_000).contains(data.count) else { return nil }
        // A Bitcoin entry begins with its version, one of Ethereum with its type or as a list.
        switch kind { case .bitcoin: guard data[1...3].allSatisfy({ $0 == 0 }), (1...3).contains(data[0]) else { return nil }; case .ethereum: guard (1...4).contains(data[0]) || data[0] >= 0xc0 else { return nil } }
        return text
    }
    func add(_ text:String,_ kind:Kind,_ node:URL) -> Bool {
        guard node.scheme == "https" || node.host() == "localhost" || node.host() == "127.0.0.1", let raw = Self.clean(text,kind), !items.contains(where:{ $0.raw == raw }) else { return false }
        items.insert(Item(kind:kind,raw:raw,node:node,made:Date()),at:0); keep(); return true
    }
    func remove(_ id:UUID) { items.removeAll { $0.id == id }; keep() }
    func again(_ id:UUID) { if let at = items.firstIndex(where:{ $0.id == id }) { items[at].state = .waiting; keep() } }
    /// Called when there is internet.
    func flush() async {
        guard !busy else { return }; busy = true; defer { busy = false }
        for id in items.filter({ $0.state == .waiting }).map(\.id) {
            guard let at = items.firstIndex(where:{ $0.id == id }) else { continue }
            let item = items[at]; items[at].state = .sending; keep()
            var request = URLRequest(url:item.node,timeoutInterval:30); request.httpMethod = "POST"; request.setValue("application/json",forHTTPHeaderField:"Content-Type")
            let method = item.kind == .ethereum ? "eth_sendRawTransaction" : "sendrawtransaction", value = item.kind == .ethereum ? "0x" + item.raw : item.raw
            request.httpBody = try? JSONSerialization.data(withJSONObject:["jsonrpc":"2.0","id":1,"method":method,"params":[value]] as [String:Any],options:[.sortedKeys])
            let state:Item.State
            do {
                let answer = try JSONSerialization.jsonObject(with:try await ask(request)) as? [String:Any]
                if let name = answer?["result"] as? String { state = .taken(name) } else { state = .refused(((answer?["error"] as? [String:Any])?["message"] as? String).map { String($0.prefix(300)) } ?? "") }
            } catch is URLError { state = .waiting } catch { state = .refused("") }
            if let at = items.firstIndex(where:{ $0.id == id }) { items[at].state = state; keep() }
        }
    }
}

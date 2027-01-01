import Foundation

/// What Dot can do with StarMesh. It can look on its own; whatever sends, shares, connects or writes waits for the owner's yes.
@MainActor enum MeshTools {
    static let source = "starmesh"
    static func all() -> [AgentTool] { StarMesh.shared.hub.settings.on ? [look,write,internet,publish] : [] }

    private nonisolated static func person(_ name:String?) async -> MeshPerson? {
        guard let name = name?.lowercased(), !name.isEmpty else { return nil }
        return await MainActor.run {
            let people = StarMesh.shared.hub.people.values.filter(\.trusted), same = people.filter { $0.title.lowercased() == name }
            if same.count == 1 { return same[0] }
            // Two who could be meant are nobody. A message must not go to the wrong one.
            let near = people.filter { $0.title.lowercased().hasPrefix(name) }; return same.isEmpty && near.count == 1 ? near[0] : nil
        }
    }
    private nonisolated static func chain(_ name:String?) async -> ChainRoom.Chain? {
        await MainActor.run { let all = Array(StarMesh.shared.hub.chain.chains.values); guard let name else { return all.count == 1 ? all[0] : nil }; let same = all.filter { $0.genesis.name.lowercased() == name.lowercased() }; return same.count == 1 ? same[0] : nil }
    }

    private static let look = AgentTool(name:"starmesh_status",about:"See the StarMesh network, which works between devices without internet: who is near, who shares internet or a model, messages that still wait, letters carried for others, chains, and how it is encrypted.",fields:[],source:source,progress:meshText("Looking around in StarMesh")) { _ in
        await MainActor.run {
            let hub = StarMesh.shared.hub, gate = StarMesh.shared.gate
            var out = [hub.running ? "Running as \(hub.name)." : "Turned on, but not running right now."]
            for node in hub.map.nodes.values.sorted(by:{ ($0.steps ?? 99) < ($1.steps ?? 99) }) {
                var parts = [MeshNames.title(hub,node),node.steps.map { "\($0) step\($0 == 1 ? "" : "s") away" } ?? "no way there now"]
                if !node.gives.mind.isEmpty { parts.append("lends the model " + node.gives.mind) }
                if let sign = node.exit { parts.append("shares its internet" + (sign.known ? " with people its owner knows" : "") + (sign.free == 0 ? ", full" : "")) }
                if let suite = hub.map.seals[node.id] { parts.append("encrypted with " + MeshSuite.kem + ", " + suite.cipher + " (post-quantum)") }
                out.append("Device: " + parts.joined(separator:", "))
            }
            if hub.map.nodes.isEmpty { out.append("No other device is in reach.") }
            let known = hub.people.values.filter(\.trusted).map(\.title).sorted(); if !known.isEmpty { out.append("People who can be written to: " + known.prefix(40).joined(separator:", ")) }
            out.append("Messages from here that have not arrived: \(hub.map.mail.count { hub.message($0) != nil }). Letters carried for others: \(hub.map.held).")
            out.append("Internet through others: " + (gate.state == .on ? "connected" : gate.active ? "looking for an exit" : "off") + ". Sharing the internet of this device: " + (hub.settings.terms.on ? "on, \(hub.guests) using it" : "off") + ".")
            for one in hub.chain.chains.values { out.append("Chain: \(one.genesis.name), \(one.genesis.kind.rawValue), \(one.book.settled.height) final blocks, \(one.book.pending.count) entries waiting") }
            // Names of devices are written by others.
            return AgentOutcome(text:out.joined(separator:"\n"),count:hub.map.nodes.count + known.count,foreign:true)
        }
    }
    private static let write = AgentTool(name:"starmesh_message",about:"Send a message to one person over StarMesh. It also works without internet; when the person is out of reach, devices that pass by carry it to them.",fields:[
        .init("to",.text,"name of the person, as starmesh_status gives it",needed:true),.init("text",.text,"the message, as the person here wants it",needed:true),.init("urgent",.flag,"only for real emergencies")
    ],source:source,progress:meshText("Writing over StarMesh"),risk:{ _ in .guarded },preview:{ input in
        guard let to = await person(input["to"]), let text = input["text"] else { return nil }
        return AgentPreview(title:meshText("Send to %@?",to.title),lines:[.init(icon:"envelope",text:text,detail:input.flag("urgent") ? meshText("Urgent") : "")],confirm:meshText("Send"),done:meshText("Sent to %@ over StarMesh",to.title))
    }) { input in
        guard let to = await person(input["to"]) else { throw AgentProblem("Nobody with exactly this name is known. Look at starmesh_status.") }
        let text = input["text"] ?? "", urgent = input.flag("urgent")
        let there = try await MainActor.run { let hub = StarMesh.shared.hub; try hub.say(text,in:to.id); if urgent, let last = hub.chats[to.id]?.entries.last { hub.hurry(last.id,in:to.id) }; return hub.map.next[to.address] != nil }
        return AgentOutcome(text:there ? "It is on its way to \(to.title), who is in reach." : "\(to.title) is out of reach. The message waits and travels with devices that pass by. It has not arrived yet.")
    }
    private static let internet = AgentTool(name:"starmesh_internet",about:"Turn StarMesh internet on or off: connect sends all apps of this device through a nearby device that shares its internet; share_on lets others use the internet of this device.",fields:[
        .init("action",.choice(["connect","disconnect","share_on","share_off"]),"what to do",needed:true)
    ],source:source,progress:meshText("Changing the internet of StarMesh"),risk:{ _ in .guarded },preview:{ input in
        switch input["action"] {
        case "connect": AgentPreview(title:meshText("Use the internet of a device nearby?"),lines:[.init(icon:"globe",text:meshText("All apps on this device go through it"))],caution:meshText("The owner of an exit can see which addresses you open, like any network can. Devices on the way there cannot."),confirm:meshText("Connect"),done:meshText("Connecting through StarMesh"))
        case "disconnect": AgentPreview(title:meshText("Disconnect from StarMesh internet?"),lines:[.init(icon:"globe",text:meshText("This device uses its own internet again"))],confirm:meshText("Disconnect"),done:meshText("Disconnected"))
        case "share_on": AgentPreview(title:meshText("Let others use the internet of this device?"),lines:[.init(icon:"share",text:meshText("Share my internet"))],caution:meshText("What they do counts as coming from your connection, and it uses your data and battery. You can stop at any time."),confirm:meshText("Share"),done:meshText("Sharing the internet of this device"))
        case "share_off": AgentPreview(title:meshText("Stop sharing the internet?"),lines:[.init(icon:"share",text:meshText("Share my internet"))],confirm:meshText("Stop"),done:meshText("Not sharing any more"))
        default: nil
        }
    }) { input in
        let action = input["action"]
        switch action {
        case "connect": await StarMesh.shared.connect()
        case "disconnect": await StarMesh.shared.gate.disconnect()
        case "share_on","share_off": await MainActor.run { let hub = StarMesh.shared.hub; if hub.settings.terms.until.map({ $0 < Date() }) == true { hub.settings.terms.until = nil }; hub.settings.terms.on = action == "share_on" }
        default: throw AgentProblem("Unknown action.")
        }
        if action == "connect" {
            for _ in 0..<12 { switch await StarMesh.shared.gate.state { case .on: return AgentOutcome(text:"Connected. All apps now go through a nearby device."); case .failed(let why): throw AgentProblem(why); default: try await Task.sleep(for:.seconds(1)) } }
            return AgentOutcome(text:"It is still looking for a device that shares its internet. It is not connected yet.")
        }
        return AgentOutcome(text:"Done.")
    }
    private static let publish = AgentTool(name:"starmesh_publish",about:"Write one statement into a StarMesh chain, for good. Never put private chats, personal details or secrets there. Only when the person clearly asks to publish on a chain.",fields:[
        .init("chain",.text,"name of the chain, as starmesh_status gives it"),.init("title",.text,"short title",needed:true),.init("text",.text,"the statement")
    ],source:source,progress:meshText("Preparing an entry"),risk:{ _ in .guarded },preview:{ input in
        guard let one = await chain(input["chain"]), let title = input["title"] else { return nil }
        return AgentPreview(title:meshText("Publish this for good?"),lines:[.init(icon:"blocks",text:title,detail:input["text"] ?? "")],
            caution:one.genesis.kind == .closed ? meshText("Every member of %@ can read it, with your name and signature, and nobody can delete it again.",one.genesis.name) : meshText("Everyone who follows %@ can read it, with your name and signature, and nobody can delete it again.",one.genesis.name),
            confirm:meshText("Publish"),done:meshText("Handed to %@",one.genesis.name))
    }) { input in
        guard let one = await chain(input["chain"]), let title = input["title"] else { throw AgentProblem("Name one of the chains from starmesh_status.") }
        let text = input["text"] ?? ""
        do { try await MainActor.run { try StarMesh.shared.hub.chain.write(.record(.init(kind:.statement,title:String(title.prefix(200)),text:String(text.prefix(1300)))),to:one.id) } }
        catch let no as ChainState.Refusal { throw AgentProblem("The chain refuses it: \(no)") }
        return AgentOutcome(text:"It waits to be put in a block. It is not final yet.")
    }
}

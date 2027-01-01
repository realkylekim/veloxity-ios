import Foundation

/// Every tool that is described costs the person something in every round. With many of them only the everyday ones
/// are sent. The others wait by kind, and the model opens a kind when it wants one. Opening allows nothing: each call
/// is still checked where it is carried out.
struct AIToolShelf:Sendable {
    struct Group:Sendable { let name:String; var tools:[AIToolSpec] }
    static let name = "more_tools"
    /// With no more than this many tools, a shelf would cost more than it saves.
    static let few = 24
    private(set) var out:[AIToolSpec]
    private(set) var groups:[Group]

    init(_ tools:[AIToolSpec],everyday:Set<String>) {
        guard tools.count > Self.few else { out = tools; groups = []; return }
        out = tools.filter { everyday.contains($0.name) }
        groups = []
        for tool in tools where !everyday.contains(tool.name) {
            let kind = String(tool.name.prefix { $0 != "_" })
            if let i = groups.firstIndex(where:{ $0.name == kind }) { groups[i].tools.append(tool) } else { groups.append(Group(name:kind,tools:[tool])) }
        }
    }
    /// What is sent now.
    var specs:[AIToolSpec] {
        guard !groups.isEmpty else { return out }
        let list = groups.map { "\($0.name): \($0.tools.map(\.name).joined(separator:", "))" }.joined(separator:"\n")
        let kinds = AIJSON.list(groups.map { .text($0.name) })
        return out + [AIToolSpec(name:Self.name,about:"Gets more tools ready to use. Give the kind that holds the one you need.\n" + list,
            schema:["type":"object","properties":["kind":["type":"string","enum":kinds]],"required":["kind"]])]
    }
    /// The tool that is meant. One that waited comes out together with its kind.
    mutating func take(_ name:String) -> AIToolSpec? {
        if let ready = out.first(where:{ $0.name == name }) { return ready }
        guard let i = groups.firstIndex(where:{ $0.tools.contains { $0.name == name } }) else { return nil }
        let group = groups.remove(at:i); out += group.tools
        return group.tools.first { $0.name == name }
    }
    mutating func open(_ kind:String) -> String? {
        guard let i = groups.firstIndex(where:{ $0.name == kind }) else { return nil }
        let group = groups.remove(at:i); out += group.tools
        return "Ready now: " + group.tools.map(\.name).joined(separator:", ")
    }
}

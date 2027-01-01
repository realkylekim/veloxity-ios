import Foundation

extension AIProbe {
    struct Estimate:Sendable {
        let ability:AIAbility, requests:Int, tokens:Int
    }
    static let estimates:[Estimate] = [
        .init(ability:.text,requests:1,tokens:24),.init(ability:.streaming,requests:1,tokens:24),
        .init(ability:.tools,requests:2,tokens:220),.init(ability:.structured,requests:1,tokens:72),
        .init(ability:.vision,requests:1,tokens:300),.init(ability:.embeddings,requests:1,tokens:2)
    ]
    func verify(model:AIModel,provider:AIProvider,abilities:[AIAbility]) async throws -> [AIAbility:AIFact] {
        guard model.provider == provider.id,abilities.allSatisfy({ a in Self.estimates.contains { $0.ability == a } }) else { throw AIBuilderHTTP.invalid }
        try AIBuilderHTTP.validate(provider)
        let adapter = try AIAdapters.of(provider.dialect)
        let line = AILine(provider:provider,secret:credential ?? AISecret(),transport:transport)
        var facts:[AIAbility:AIFact] = [:]
        func ask(_ request:AIRequest) async throws -> AIAnswer {
            var answer = AIAnswer(), bytes = 0
            for try await event in adapter.stream(request,line) {
                try Task.checkCancellation()
                if case .text(let t) = event { bytes += t.utf8.count }
                guard bytes < 65536 else { throw AIBuilderHTTP.large }
                answer.add(event)
            }
            guard answer.stop != nil else { throw AIFault(.interrupted,"Incomplete answer.") }
            return answer
        }
        for a in abilities where facts[a] == nil {
            try Task.checkCancellation()
            var r = AIRequest(model:model.name,messages:[AIMessage(.user,"Reply OK.")])
            r.streams = a == .streaming; r.limit = 12
            let yes:Bool
            do {
                switch a {
                case .text,.streaming:
                    if a == .streaming && provider.dialect == .custom && provider.custom?.chat.flow == .whole { yes = false }
                    else { yes = try await !ask(r).text.isEmpty }
                case .tools:
                    r.messages = [.init(.user,"Call check once. Then repeat its result.")]
                    r.limit = 48; r.choice = .required
                    r.tools = [.init(name:"check",about:"Return a word.",schema:["type":"object","properties":[:],"additionalProperties":false])]
                    let answer = try await ask(r)
                    guard let call = answer.calls.first,call.name == "check",call.broken == nil else { yes = false; break }
                    r.messages += [answer.message,.init(.tool,[.result(.init(id:call.id,name:call.name,text:"lime"))])]
                    r.choice = .auto
                    yes = try await ask(r).text.lowercased().contains("lime")
                case .structured:
                    r.schema = ["type":"object","properties":["ok":["type":"boolean"]],"required":["ok"],"additionalProperties":false]
                    r.messages = [.init(.user,"Return JSON with ok true.")]
                    yes = try await AIJSON(ask(r).text) == ["ok":true]
                case .vision:
                    r.messages = [.init(.user,[.text("Name this color in English."),.media(.init(.image,"image/png",Self.png()))])]
                    yes = try await ask(r).text.lowercased().contains("red")
                case .embeddings:
                    let result = try await adapter.embed(["ok"],model:model.name,line)
                    yes = result.vectors.count == 1 && !result.vectors[0].isEmpty && result.vectors[0].allSatisfy(\.isFinite)
                default: throw AIBuilderHTTP.invalid
                }
                facts[a] = .init(answer:yes ? .yes : .no,source:.tested)
            } catch {
                try Task.checkCancellation()
                facts[a] = .init(answer:(error as? AIFault)?.kind == .unsupported ? .no : .unknown,source:.tested)
            }
        }
        return facts
    }
    private static func png() -> Data {
        func be(_ n:UInt32) -> Data { withUnsafeBytes(of:n.bigEndian) { Data($0) } }
        func chunk(_ name:String,_ bytes:Data) -> Data {
            let value = Data(name.utf8) + bytes
            var crc = UInt32.max
            for b in value {
                crc ^= UInt32(b)
                for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) }
            }
            return be(UInt32(bytes.count)) + value + be(~crc)
        }
        var pixels = Data()
        for _ in 0..<32 { pixels.append(0); for _ in 0..<32 { pixels.append(contentsOf:[255,0,0]) } }
        var a:UInt32 = 1,b:UInt32 = 0
        for v in pixels { a = (a+UInt32(v))%65521; b = (a+b)%65521 }
        let n = UInt16(pixels.count)
        var z = Data([120,1,1])
        for v in [n,~n] { z.append(UInt8(truncatingIfNeeded:v)); z.append(UInt8(v >> 8)) }
        z += pixels + be((b << 16)|a)
        var data = Data([137,80,78,71,13,10,26,10])
        data += chunk("IHDR",be(32)+be(32)+Data([8,2,0,0,0]))
        data += chunk("IDAT",z); data += chunk("IEND",Data())
        return data
    }
}

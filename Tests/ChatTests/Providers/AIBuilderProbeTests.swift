import XCTest
import Foundation
@testable import Veloxity

final class AIBuilderProbeTests:XCTestCase {
    func testSignatures() async throws {
        let cases:[(String,String,String,String)] = [
            ("ollama","/api/version",#"{"version":"1.0"}"#,"/api/tags"),
            ("llamacpp","/props",#"{"default_generation_settings":{},"total_slots":2}"#,"/v1/models"),
            ("koboldcpp","/api/extra/version",#"{"result":"KoboldCpp","version":"1"}"#,"/v1/models"),
            ("lmstudio","/api/v0/models",#"{"data":[{"id":"🍎","state":"loaded"}]}"#,"/api/v0/models"),
            ("lmstudio","/api/v1/models",#"{"models":[{"key":"🍎","type":"llm"}]}"#,"/api/v1/models"),
            ("sglang","/server_info",#"{"model_path":"local","load":0.25}"#,"/v1/models"),
            ("localai","/system",#"{"backends":[],"loaded_models":[]}"#,"/v1/models"),
            ("litellm","/health/readiness",#"{"status":"healthy","db":"connected"}"#,"/v1/models"),
            ("vllm","/v1/models",#"{"data":[{"id":"🍎","owned_by":"vllm"}]}"#,"/v1/models"),
            ("jan","/v1/models",#"{"data":[{"id":"🍎","owned_by":"jan"}]}"#,"/v1/models"),
            ("anthropic","/v1/models",#"{"data":[{"id":"🍎","display_name":"Test"}]}"#,"/v1/models"),
            ("gemini","/v1beta/models",#"{"models":[{"name":"models/🍎","inputTokenLimit":24}]}"#,"/v1beta/models"),
            ("cohere","/v1/models",#"{"models":[{"name":"🍎","endpoints":["chat"]}]}"#,"/v1/models"),
            ("other","/models",#"{"object":"list","data":[{"id":"🍎"}]}"#,"/models")
        ]
        for (kind,endpoint,signature,list) in cases {
            let server = try AIBuilderLoopback { r in
                XCTAssertEqual(r.method,"GET"); XCTAssertNil(r.body); XCTAssertNil(r.headers["authorization"])
                if r.path == endpoint {
                    if kind == "anthropic" && r.headers["anthropic-version"] == nil { return .init("{}",401) }
                    return .init(signature)
                }
                if r.path == list { return .init(kind == "ollama" ? #"{"models":[{"name":"🍎"}]}"# : #"{"data":[{"id":"🍎"}]}"#) }
                return .init("{}",404)
            }
            defer { server.stop() }
            var settings = AINetwork(); settings.plain = true
            let probe = AIProbe(transport:AIBuilderTestTransport(),network:settings)
            let plan = try probe.plan("127.0.0.1:\(server.port)/chat/completions")
            XCTAssertTrue(plan.credentialRequests.isEmpty)
            let report = try await probe.run(plan,confirmedHost:"127.0.0.1")
            XCTAssertEqual(report.provider?.service,kind)
            XCTAssertEqual(report.models.first?.name,"🍎",kind)
            XCTAssertEqual(report.models.first?.can(.vision),.unknown)
            if kind == "sglang" { XCTAssertEqual(report.load,0.25) }
            if kind == "gemini" { XCTAssertEqual(report.models.first?.context,24) }
            if ["lmstudio","jan","vllm","llamacpp","koboldcpp","litellm","localai","sglang"].contains(kind) {
                XCTAssertEqual(report.provider?.base,server.url+"/v1")
            }
        }
    }

    func testNearby() async throws {
        let server = try AIBuilderLoopback { r in
            XCTAssertNil(r.headers["authorization"]); XCTAssertNil(r.headers["x-api-key"])
            if r.path == "/api/version" { return .init(#"{"version":"2.1"}"#) }
            XCTAssertEqual(r.path,"/api/tags")
            return .init(#"{"models":[],"load":0.3}"#)
        }
        defer { server.stop() }
        let discovery = AIDiscovery(transport:AIBuilderTestTransport())
        XCTAssertThrowsError(try discovery.authorised(["192.168.0.0/24"]))
        XCTAssertThrowsError(try discovery.authorised(["example.com"]))
        var results:[AINearby] = []
        for await nearby in try discovery.authorised(["127.0.0.1:\(server.port)"]) { results.append(nearby) }
        XCTAssertEqual(results.count,1); XCTAssertEqual(results.first?.kind,"ollama")
        XCTAssertEqual(results.first?.load,0.3); XCTAssertEqual(results.first?.models,0)
    }

    func testVerifyAndDiagnosis() async throws {
        let server = try AIBuilderLoopback { r in
            XCTAssertEqual(r.headers["authorization"],"Bearer fixture")
            if r.path == "/models" { return .init(#"{"items":[{"name":"test"}]}"#,headers:["Date":"Sun, 06 Nov 1994 08:49:37 GMT"]) }
            if r.path == "/embed" { return .init(#"{"vectors":[[1]]}"#) }
            XCTAssertEqual(r.path,"/ask")
            let m = r.body?["m"]?.list ?? []
            if m.count > 1 { XCTAssertEqual(m.last?["tool_call_id"],"c"); return .init(#"{"answer":"lime"}"#) }
            if r.body?["tools"] != nil { return .init(#"{"id":"c","name":"check","args":{}}"#) }
            if r.body?["schema"] != nil { return .init(#"{"answer":"{\"ok\":true}"}"#) }
            if let image = m.first?["content"]?[1]?["image_url"]?["url"]?.text {
                XCTAssertTrue(image.hasPrefix("data:image/png;base64,iVBOR")); return .init(#"{"answer":"red"}"#)
            }
            if r.body?["s"] == true { return .init("data: {\"delta\":\"OK\"}\n\ndata: [DONE]\n\n",type:"text/event-stream") }
            return .init(#"{"answer":"OK"}"#)
        }
        defer { server.stop() }
        AIBuilder.register()
        let transport = AIBuilderTestTransport()
        var p = AIProvider(), c = AICustom()
        p.base = server.url; p.dialect = .custom; p.network.plain = true; p.service = "openai"
        c.chat = .init(path:"/ask",body:["m":"{{messages}}","s":"{{stream}}","tools":"{{tools}}","schema":"{{schema}}"])
        c.reading = .init(text:"$.delta",whole:"$.answer",callID:"$.id",callName:"$.name",callArguments:"$.args")
        c.list = .init(path:"/models",method:"GET",flow:.whole); c.listNames = "$.items[*].name"
        c.embeddings = .init(path:"/embed",body:["texts":"{{texts}}"],flow:.whole); c.embeddingsVectors = "$.vectors[*]"
        p.custom = c
        let line = AILine(provider:p,secret:.init(key:"fixture"),transport:transport)
        let probe = AIProbe(transport:transport,credential:line.secret,network:p.network)
        let facts = try await probe.verify(model:.init(name:"test",provider:p.id),provider:p,abilities:AIProbe.estimates.map(\.ability))
        XCTAssertEqual(facts.count,6)
        for (key,value) in facts { XCTAssertEqual(value,.init(answer:.yes,source:.tested),key.rawValue) }
        XCTAssertEqual(server.hits,7)
        let diagnosis = AIDiagnosis(line:line)
        let report = try await diagnosis.run(model:"test")
        XCTAssertEqual(report.map(\.step),["address","dns","tcp","tls","time","auth","list","firstToken","answer"])
        XCTAssertEqual(report[4].code,"clockSkew"); XCTAssertEqual(report.last?.code,"complete")
        XCTAssertTrue(report.allSatisfy { $0.seconds >= 0 })
    }
}

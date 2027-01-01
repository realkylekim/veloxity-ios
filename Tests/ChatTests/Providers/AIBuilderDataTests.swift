import Foundation
import XCTest
@testable import Veloxity

final class AIBuilderDataTests:XCTestCase {
    func testCatalogue() throws {
        XCTAssertEqual(Set(AICatalogue.all.map(\.id)).count,32)
        for service in AICatalogue.all {
            let p = try service.provider(places:["resource":"a","region":"us-east-1","project":"b","account":"c"])
            XCTAssertFalse(p.base.contains("{"))
            XCTAssertFalse(p.network.plain)
            XCTAssertEqual(p.service,service.id)
        }
        XCTAssertThrowsError(try AICatalogue.entry("azure")?.provider(places:["resource":"bad.org/"]))
    }
    func testPath() throws {
        let root:AIJSON = ["a":[["n":"BLUE","v":1,"b":false],["n":"Red","v":4],["n":"green","v":3]],"x.y":"12"]
        let cases:[(String,[AIJSON])] = [
            ("$",[root]),("$['x.y'] | number",[12]),("a[-1].n",["green"]),("$.a[1:3].v",[4,3]),
            ("$.a[::-1].v",[3,4,1]),("$.a[::2].v",[1,3]),("$..v",[1,4,3]),
            ("$.a[?(@.b && @.v < 2 || @.n=='Red')].n | lower",["blue","red"]),
            ("$.a[?(@.n!='Red' && @.v>1)].n",["green"]),("$.a[*].n | join:','",["BLUE,Red,green"]),
            ("$.a[*].v | first | text",["1"]),("$.a[1].n | base64",["UmVk"]),("$.a[-5]",[]),
            ("$.a[?(@.v==4)].n",["Red"]),("$..['x.y']",["12"])
        ]
        for (path,want) in cases { XCTAssertEqual(try AIJSONPath(path).read(root),want,path) }
        XCTAssertEqual(try AIJSONPath("$ | date").read("1970-01-01T00:00:00Z").first?.double,0)
        for path in ["$.a[::0]","$.[","$..","$|bad","$.a[?(@.n=4)]"] { XCTAssertThrowsError(try AIJSONPath(path)) }
        XCTAssertThrowsError(try AIJSONPath("$..*..*..*..*..*..*").read((0..<32).reduce(AIJSON.null) { v,_ in [v] }))
        let trial = try AIReadingTrial(.init(text:"$.a[0].n",output:"$.missing"))
        let matches = try trial.run(root.string)[0]
        XCTAssertEqual(matches.first?.values,[]); XCTAssertEqual(matches.last?.values,["BLUE"])
    }
    func testCurl() throws {
        let samples:[(String,AIDialect)] = [
            ("api.openai.com/v1/responses",.openAIResponses),("api.anthropic.com/v1/messages",.anthropic),
            ("generativelanguage.googleapis.com/v1beta/models/x:generateContent",.gemini),
            ("api.x.ai/v1/chat/completions",.openAIChat),("api.deepseek.com/chat/completions",.openAIChat),
            ("api.cohere.com/v2/chat",.cohere),("api.replicate.com/v1/predictions",.replicate),
            ("localhost:11434/api/chat",.ollama),("api.cloudflare.com/client/v4/accounts/a/ai/run/x",.cloudflare),
            ("bedrock-runtime.example/model/x/converse",.bedrock),("api.groq.com/openai/v1/chat/completions",.openAIChat)]
        for (host,dialect) in samples {
            let result = try AICurl.parse("curl --url 'https://\(host)' \\\n -XPOST -H \"Authorization: Bearer sample\" --json '{\"model\":\"m\"}'")
            XCTAssertEqual(result.provider.dialect,dialect,host)
            XCTAssertEqual(result.secret?.key,"sample")
            XCTAssertFalse(String(decoding:try JSONEncoder().encode(result.provider),as:UTF8.self).contains("sample"))
        }
        let raw = try AICurl.parse(#"curl https://example.test/run -H 'x-api-key: $MY_KEY' --data-raw '{"prompt":"p","stream":true,"model":"m","messages":[]}'"#)
        XCTAssertEqual(raw.provider.custom?.chat.body,["prompt":"{{prompt}}","stream":"{{stream}}","model":"{{model}}","messages":"{{messages}}"])
        XCTAssertEqual(raw.secret?.key,""); XCTAssertEqual(raw.variables,["$MY_KEY"])
        let get = try AICurl.parse("curl -G -d 'key=hi&limit=4' https://example.test/find")
        XCTAssertEqual(get.provider.auth,.query(name:"key")); XCTAssertEqual(get.secret?.key,"hi")
        let basic = try AICurl.parse("curl https://example.test/ask -u 'me:a:b' -d '{}' ")
        XCTAssertEqual(basic.secret?.key,"a:b")
        XCTAssertThrowsError(try AICurl.parse("curl https://x -d @file"))
    }
    func testOpenAPI() throws {
        let json = #"{"openapi":"3.0.3","servers":[{"url":"https://example.test/v1"}],"paths":{"/chat/completions":{"post":{}}},"components":{"securitySchemes":{"auth":{"type":"http","scheme":"bearer"}}}}"#
        let p = try AIOpenAPI.parse(json)
        XCTAssertEqual(p.dialect,.openAIChat); XCTAssertEqual(p.auth,.bearer)
        let yaml = """
        openapi: 3.1.0
        info:
          title: 'Local: Test'
          description: |-
            multiline
            next line
        servers:
          - url: https://example.test/v2
            description: example
        security:
          - token: []
        components:
          securitySchemes:
            token: {type: apiKey, in: header, name: X-Service-Key}
          schemas:
            Body:
              type: object
              properties:
                prompt: {type: string}
                stream: {type: boolean}
                max_tokens: {type: integer}
        paths:
          /ask:
            post:
              requestBody:
                content:
                  application/json:
                    schema:
                      $ref: '#/components/schemas/Body'
              responses:
                '200':
                  content:
                    text/event-stream: {}
          /vectors:
            post:
              requestBody:
                content:
                  application/json:
                    schema: {properties: {texts: {type: array}}}
          /models:
            get: {}
        """
        let custom = try AIOpenAPI.parse(yaml)
        XCTAssertEqual(custom.name,"Local: Test")
        XCTAssertEqual(custom.auth,.header(name:"X-Service-Key",prefix:""))
        XCTAssertEqual(custom.custom?.chat.body,["prompt":"{{prompt}}","stream":"{{stream}}","max_tokens":"{{limit}}"])
        XCTAssertEqual(custom.custom?.chat.flow,.sse); XCTAssertEqual(custom.custom?.list?.path,"/models")
        XCTAssertEqual(custom.custom?.embeddings?.body,["texts":"{{texts}}"])
        for replacement in ["https://example.test/schema","#/paths/~1ask/post/requestBody/content/application~1json/schema"] {
            XCTAssertThrowsError(try AIOpenAPI.parse(yaml.replacingOccurrences(of:"#/components/schemas/Body",with:replacement)))
        }
        XCTAssertThrowsError(try AIOpenAPI.parse(yaml.replacingOccurrences(of:"Body:",with:"Body: &anchor")))
    }
    func testProfile() throws {
        var p = AIProvider(), c = AICustom()
        p.base = "http://user:hidden@localhost:8888/path?token=hidden&format=json"
        p.dialect = .custom; p.network.plain = true; p.grants.answers[.health] = .allow
        p.headers = ["Authorization":"Bearer hidden","X-Key":"hidden","Accept":"application/json"]
        p.query = ["access_token":"hidden"]; p.network.proxy = "https://hidden@proxy"
        c.chat = .init(path:"/run?api_key=hidden",body:["password":"hidden","q":"{{prompt}}"],headers:["Cookie":"hidden"])
        p.custom = c; p.models = [.init(name:"m",provider:p.id)]
        let profile = try AIProfile.export(p)
        XCTAssertFalse(String(decoding:profile.data,as:UTF8.self).contains("hidden"))
        XCTAssertTrue(profile.omitted.contains("headers.X-Key"))
        let result = try AIProfile.parse(profile.data)
        XCTAssertTrue(result.untrusted); XCTAssertFalse(result.provider.network.plain); XCTAssertFalse(result.provider.isOn)
        XCTAssertNotEqual(result.provider.id,p.id); XCTAssertEqual(result.provider.models.first?.provider,result.provider.id)
        XCTAssertEqual(result.provider.grants.answer(.health),.ask); XCTAssertEqual(result.provider.grants.answer(.conversation),.ask)
        XCTAssertEqual(result.provider.query,["format":"json"])
        p.custom?.chat.path = "//other.test/ask"
        XCTAssertThrowsError(try AIProfile.export(p))
    }
    func testPairing() throws {
        let a = AIServe.Device(), b = AIServe.Device(), code = AIServe.code()
        func connect(_ client:AIPairing,_ server:AIPairing) throws {
            let reply = try XCTUnwrap(server.receive(client.start()))
            let mac = try XCTUnwrap(client.receive(reply))
            let ok = try XCTUnwrap(server.receive(mac))
            XCTAssertNil(try client.receive(ok)); XCTAssertEqual(client.peer,b.publicKey); XCTAssertEqual(server.peer,a.publicKey)
        }
        let client = try AIPairing(.client,device:a,code:code), server = try AIPairing(.server,device:b,code:code)
        try connect(client,server)
        let packet = try client.seal(Data([1,2,3]))
        var changed = packet; changed[15] ^= 1
        XCTAssertThrowsError(try server.open(changed))
        XCTAssertEqual(try server.open(packet),Data([1,2,3])); XCTAssertThrowsError(try server.open(packet))
        XCTAssertEqual(try client.open(server.seal(Data([4]))),Data([4]))
        let next = try AIPairing(.server,device:b,reconnect:a.publicKey)
        try connect(AIPairing(.client,device:AIServe.Device(privateKey:a.privateKey),reconnect:b.publicKey),next)
        XCTAssertThrowsError(try next.open(packet))
        let locked = try AIPairing(.server,device:b,code:"111111")
        for _ in 0..<3 {
            let wrong = try AIPairing(.client,device:a,code:"222222")
            let challenge = try XCTUnwrap(locked.receive(wrong.start()))
            let proof = try XCTUnwrap(wrong.receive(challenge))
            XCTAssertThrowsError(try locked.receive(proof))
        }
        XCTAssertEqual(locked.state,.locked)
    }
}

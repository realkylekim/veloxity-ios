import XCTest
@testable import Veloxity

final class PreviewTests:XCTestCase {
    func testServers() {
        // Samples from python3 -m http.server, node:http, Vite and node --inspect on loopback.
        let python = ["Server":"SimpleHTTP/0.6 Python/3.12.10","Content-type":"text/html; charset=utf-8"]
        let node = ["Content-Type":"text/html","Content-Length":"39","Connection":"keep-alive"]
        let vite = #"<script type="module" src="/@vite/client"></script>"#
        XCTAssertEqual(LocalServer.recognise(program:"",headers:python,body:"<title>Directory listing for /</title>"),.python)
        XCTAssertEqual(LocalServer.recognise(program:"/home/python/bin/node /tmp/rails/server.cjs",headers:node,body:"<title>Node test</title>hello from node"),.node)
        XCTAssertEqual(LocalServer.recognise(program:"node",headers:[:],body:vite),.vite)
        XCTAssertFalse(LocalServers.Answer(status:400,body:"WebSockets request was expected").site)
        XCTAssertFalse(LocalServers.Answer(status:426).site)
        XCTAssertTrue(LocalServers.Answer(status:400,body:"Bad Request").site)
        XCTAssertTrue(LocalServers.Answer(status:503).site)
        XCTAssertEqual(LocalServer.recognise(program:"/node/bin/python3 -m http.server",headers:[:],body:""),.python)
        XCTAssertEqual(LocalServer.recognise(program:"node /next/flask/astro/serve.js",headers:[:],body:""),.node)
        XCTAssertEqual(LocalServer.recognise(program:"/tmp/php/bin/unknown",headers:[:],body:""),.other)
    }
    func testFrameworkSigns() {
        let cases:[(String,[String:String],String,LocalServer.Kind)] = [
            ("node",["X-Powered-By":"Next.js"],"",.next),("",[:],"__NEXT_DATA__",.next),
            ("",[:],"/_next/static/",.next),("",[:],"window.__NUXT__",.nuxt),
            ("node node_modules/.bin/webpack-dev-server",[:],"",.react),("vue-cli-service serve",[:],"",.vue),
            ("",[:],"data-sveltekit-preload-data",.svelte),("",[:],"<astro-island>",.astro),
            ("ng serve",[:],"",.angular),("",["server":"Werkzeug/3.1.3 Python/3.12"],"",.flask),
            ("",[:],"csrfmiddlewaretoken",.django),("",["SERVER":"WSGIServer/0.2 CPython/3.12"],"",.django),
            ("",["Server":"uvicorn"],"",.fastapi),("",["x-powered-by":"Express"],"",.node),
            ("",[:],"jupyter-config-data",.jupyter),("",["X-Powered-By":"PHP/8.3"],"",.php),
            ("ruby bin/rails server",[:],"",.rails)
        ]
        for (program,headers,body,kind) in cases {
            XCTAssertEqual(LocalServer.recognise(program:program,headers:headers,body:body),kind)
        }
        XCTAssertEqual(Set(LocalServer.Kind.allCases.map(\.displayName)).count,LocalServer.Kind.allCases.count)
    }
    func testChunks() {
        let message = "\u{1b}]8;;https://elsewhere.invalid\u{1b}\\➜ Local: http://localhost:\u{1b}[1m5173\u{1b}[22m/\u{1b}]8;;\u{7}\r\n" +
            "(http://127.0.0.1:8888/tree?token=abc&next=1). http://localhost:5173/\n"
        var stream = WebLinks()
        let links = message.flatMap { stream.feed(String($0)) }
        XCTAssertEqual(links.map(\.absoluteString),["http://localhost:5173/","http://127.0.0.1:8888/tree?token=abc&next=1"])
        XCTAssertEqual(stream.feed(message),[])
        stream.reset()
        XCTAssertEqual(stream.feed(message),links)
        XCTAssertEqual(stream.feed("http://localhost:5"),[])
        XCTAssertEqual(stream.feed("181/log"),[])
        XCTAssertEqual(stream.feed("").first?.port,5181)
    }
    func testLocalOnly() {
        let text = "🌱 [https://site.localhost:444/a(b)] http://0.0.0.0:80/ http://[::]:3000/ http://[::1] http://127.3.4.5:8000/"
        let links = WebLinks.inLine(text)
        XCTAssertEqual(links.map { $0.1.absoluteString },["https://site.localhost:444/a(b)","http://localhost:80/","http://localhost:3000/","http://[::1]","http://127.3.4.5:8000/"])
        XCTAssertEqual(links.first.map { String(text[$0.0]) },"https://site.localhost:444/a(b)")
        for host in ["localhost.com","a.localhost.evil","localhost@outside","127.0.0.256","127.0.0.1.evil","[::2]","localhost:65536","localhost:0","localhost%2ecom","localhost\\@outside","10.0.0.1"] {
            XCTAssertTrue(WebLinks.inLine("http://\(host)/").isEmpty,host)
        }
        var stream = WebLinks()
        XCTAssertEqual(stream.feed("http://localhost/"+String(repeating:"x",count:50000)+" http://localhost:80/\n").count,1)
    }

    @MainActor func testLifecycle() async throws {
        let computer = UUID(), id = LocalServer.ID(computer:computer,port:5173)
        var came = 0, back = 0, calls = [URL]()
        let book = LocalServers(probe:{ url in
            calls.append(url)
            guard url.host == "127.0.0.1", url.scheme == "https" else { return nil }
            return .init(status:200,body:"<title>Preview test</title>")
        })
        book.arrived = { _ in came += 1 }; book.returned = { _ in back += 1 }
        book.heard(computer:computer,pid:7,port:id.port,open:true,program:"vite")
        await book.check(id)
        let first = try XCTUnwrap(book.servers(of:computer).first)
        XCTAssertEqual(first.address.absoluteString,"https://127.0.0.1:5173/")
        XCTAssertEqual(first.state,.ready); XCTAssertEqual(first.title,"Preview test")
        XCTAssertEqual(calls.first?.absoluteString,"http://localhost:5173/")
        book.heard(computer:computer,pid:7,port:id.port,open:false,program:"")
        XCTAssertEqual(book.all.first?.state,.stopped)
        book.heard(computer:computer,pid:9,port:id.port,open:true,program:"vite")
        book.heard(computer:computer,pid:7,port:id.port,open:false,program:"")
        await book.check(id)
        XCTAssertEqual(book.all.first?.id,first.id); XCTAssertEqual(book.all.first?.pid,9)
        XCTAssertEqual(came,1); XCTAssertEqual(back,1)
        book.forget(computer:computer)
        XCTAssertTrue(book.all.isEmpty)
    }
    @MainActor func testRetryAndExpiry() async {
        let computer = UUID(), beginning = Date(timeIntervalSince1970:0)
        var time = beginning, attempts = [Double]()
        let book = LocalServers(probe:{ url in
            if url.host == "localhost", url.scheme == "http" { attempts.append(time.timeIntervalSince(beginning)) }
            return attempts.count == 7 ? .init(status:503) : nil
        },now:{ time },sleep:{ time.addTimeInterval($0) })
        book.heard(computer:computer,pid:7,port:8080,open:true,program:"node")
        for _ in 0..<100 where book.all.isEmpty { await Task.yield() }
        XCTAssertEqual(attempts.map { Int(($0*1000).rounded()) },[0,400,1000,2000,4000,8000,15000])
        XCTAssertEqual(book.all.first?.state,.failing(503))
        book.heard(computer:computer,pid:7,port:8080,open:false,program:"")
        for _ in 0..<100 where !book.all.isEmpty { await Task.yield() }
        XCTAssertTrue(book.all.isEmpty)
        XCTAssertEqual(time.timeIntervalSince(beginning),615,accuracy:0.001)
    }
    @MainActor func testNoiseAndConcurrency() async {
        let computer = UUID()
        var active = 0, peak = 0, calls = 0
        let book = LocalServers(probe:{ url in
            calls += 1; active += 1; peak = max(peak,active)
            await Task.yield()
            active -= 1
            return .init(status:url.port == 8888 ? 426 : 200)
        })
        book.ignore(port:5900,of:computer)
        for (port,program) in [(5900,"screen"),(9229,"node"),(22,"/usr/bin/sshd"),(5901,"Xvnc"),(33,"dbus-daemon"),(35,"dot-agent"),(8888,"node")] {
            book.heard(computer:computer,pid:7,port:port,open:true,program:program)
        }
        for port in 8000..<8020 { book.heard(computer:computer,pid:9,port:port,open:true,program:"node") }
        for _ in 0..<500 where book.all.count < 20 { await Task.yield() }
        XCTAssertLessThanOrEqual(peak,4); XCTAssertEqual(calls,21)
        XCTAssertEqual(book.all.count,20)
        XCTAssertFalse(book.all.contains { $0.port == 8888 })
    }
    @MainActor func testRecord() {
        let record = PageRecord()
        let line = ["type":"console","level":"log","text":"Started"]
        record.take([line,line])
        XCTAssertEqual(record.console.first?.count,2)
        let request:[String:Any] = ["type":"request","id":"1","url":"http://localhost:35182/?token=private","method":"GET","status":200,
            "kind":"fetch","start":10,"duration":6,"body":"<title>Node test</title>hello from node",
            "requestHeaders":["Cookie":"private","AUTHORIZATION":"private"],"headers":["Set-Cookie":"private","Content-Type":"text/html"]]
        record.take([request])
        XCTAssertEqual(record.requests.first?.headers,["content-type":"text/html"])
        XCTAssertEqual(record.requests.first?.requestHeaders,[:])
        XCTAssertEqual(record.requests.first?.body,"<title>Node test</title>hello from node")
        XCTAssertFalse(record.summary(errorsOnly:false).contains("private"))
        XCTAssertTrue(record.summary(errorsOnly:true).isEmpty)
        record.take([["type":"error","message":"Resource failed to load"]])
        XCTAssertTrue(record.summary(errorsOnly:true).contains("Resource failed"))
        record.take([["type":"connection","kind":"websocket","id":"a","url":"ws://localhost/","state":"open","received":1] as [String:Any]])
        record.take([["type":"load","resources":9,"load":107,"transferred":238049] as [String:Any]])
        XCTAssertEqual(record.connections.first?.received,1); XCTAssertEqual(record.load.load,107)
        record.clear()
        XCTAssertTrue(record.console.isEmpty && record.requests.isEmpty && record.errors.isEmpty && record.connections.isEmpty)
        XCTAssertNil(record.load.load)
    }
    @MainActor func testLimits() {
        var time = 0.0
        let record = PageRecord(now:{ time })
        let event:[String:Any] = ["type":"console","level":"warn","text":"still works"]
        for invalid in [true,-1,Double.infinity,Double.nan,0.5,"10"] as [Any] {
            record.take([event.merging(["line":invalid]) { $1 }])
        }
        record.take([event.merging(["text":String(repeating:"界",count:1400)]) { $1 }])
        record.take(Array(repeating:event,count:41))
        XCTAssertTrue(record.console.isEmpty)
        for _ in 0..<50 { record.take(Array(repeating:event,count:40)) }
        XCTAssertLessThanOrEqual(record.console.first?.count ?? 999,240)
        time += 1
        record.take([["type":"console","level":"debug","text":"[vite] connected."]])
        XCTAssertEqual(record.console.last?.level,"debug")
    }
    @MainActor func testCloseDuringProbe() async {
        let computer = UUID()
        var waiting:CheckedContinuation<LocalServers.Answer?,Never>?
        let book = LocalServers(probe:{ _ in await withCheckedContinuation { waiting = $0 } })
        book.heard(computer:computer,pid:7,port:35182,open:true,program:"node")
        for _ in 0..<100 where waiting == nil { await Task.yield() }
        XCTAssertNotNil(waiting)
        book.heard(computer:computer,pid:7,port:35182,open:false,program:"")
        waiting?.resume(returning:.init(status:200,body:"<title>Node test</title>hello from node"))
        await Task.yield()
        XCTAssertTrue(book.all.isEmpty)
    }
    @MainActor func testUntrustedRequest() {
        let record = PageRecord()
        let request:[String:Any] = ["type":"request","id":"1","url":"http://localhost/","method":"GET",
            "status":200,"kind":"fetch","start":0,"duration":2,"body":"hello"]
        for invalid in [["duration":Double.nan],["status":true],["status":700],["body":String(repeating:"a",count:4097)],
                        ["headers":["x-test":"a\r\nCookie: private"]]] as [[String:Any]] {
            record.take([request.merging(invalid) { $1 }])
        }
        XCTAssertTrue(record.requests.isEmpty)
        for mime in ["application/octet-stream","text/event-stream"] {
            record.take([request.merging(["headers":["content-type":mime]]) { $1 }])
            XCTAssertEqual(record.requests.first?.body,"")
        }
        XCTAssertEqual(record.requests.count,1)
    }
}

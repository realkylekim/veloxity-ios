import Network
import WebKit
import XCTest
@testable import Veloxity

/// The wall, the certificates, the gate and the filter lists.
final class GuardTests:XCTestCase {
    private static let chains:[String:[String]] = [
        "inter":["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"],
        "fine":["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"],
        "named":["MIICezCCAiKgAwIBAgIJAL+s+zKn0xzdMAkGByqGSM49BAEwMDELMAkGA1UEBhMCR0IxDjAMBgNVBAoMBVBsYWluMREwDwYDVQQDDAhQbGFpbiBDQTAeFw0yNjEyMjQwMzIwMjBaFw0yODExMjMwMzIwMjBaMDUxCzAJBgNVBAYTAkNOMRIwEAYDVQQKDAlTb21lIFNob3AxEjAQBgNVBAMMCXNob3AudGVzdDCCAUswggEDBgcqhkjOPQIBMIH3AgEBMCwGByqGSM49AQECIQD/////AAAAAQAAAAAAAAAAAAAAAP///////////////zBbBCD/////AAAAAQAAAAAAAAAAAAAAAP///////////////AQgWsY12Ko6k+ez671VdpiGvGUdBrDMU7D2O848PifSYEsDFQDEnTYIhucEk2pmeOETnSa3gZ9+kARBBGsX0fLhLEJH+Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT+NC4v4af5uO5+tKfA+eFivOM1drMV7Oy7ZAaDe/UfUCIQD/////AAAAAP//////////vOb6racXnoTzucrC/GMlUQIBAQNCAARBoL+VJCUV6aLMZp10EHT+BIjYJzdMu5iWiXVrnrjRzD5BCLoiYYiujAf3k29FN9St1kGTbwQO1rXSQEGEgZxioy0wKzAUBgNVHREEDTALgglzaG9wLnRlc3QwEwYDVR0lBAwwCgYIKwYBBQUHAwEwCQYHKoZIzj0EAQNIADBFAiA8YnMEvxOM0aDpjjcaVUOJt42Yrz7lfwRVYnHjTaQyrwIhAK8bejP9gFZIEJJQVfXaPTGG/ZHY7RXg2d4GHS7CpATD","MIICczCCAhqgAwIBAgIJAOxcOU4+fy/PMAkGByqGSM49BAEwRzELMAkGA1UEBhMCR0IxHzAdBgNVBAoMFlRydXN0QXNpYSBUZWNobm9sb2dpZXMxFzAVBgNVBAMMDlRydXN0QXNpYSBSb290MB4XDTI2MTIyNDAzMjAyMFoXDTQ2MTIxOTAzMjAyMFowMDELMAkGA1UEBhMCR0IxDjAMBgNVBAoMBVBsYWluMREwDwYDVQQDDAhQbGFpbiBDQTCCAUswggEDBgcqhkjOPQIBMIH3AgEBMCwGByqGSM49AQECIQD/////AAAAAQAAAAAAAAAAAAAAAP///////////////zBbBCD/////AAAAAQAAAAAAAAAAAAAAAP///////////////AQgWsY12Ko6k+ez671VdpiGvGUdBrDMU7D2O848PifSYEsDFQDEnTYIhucEk2pmeOETnSa3gZ9+kARBBGsX0fLhLEJH+Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT+NC4v4af5uO5+tKfA+eFivOM1drMV7Oy7ZAaDe/UfUCIQD/////AAAAAP//////////vOb6racXnoTzucrC/GMlUQIBAQNCAAS4OiOXZMEWn/uX8qFI2OdpmB64KVMBdb7t4r5SDxnfmM3lDZJET39OCrFTyY8d2mA5Fr6mrAC0pWifz3PlKOixoxMwETAPBgNVHRMBAf8EBTADAQH/MAkGByqGSM49BAEDSAAwRQIgRG8V/3VgmdXdnhleqv1PxLd3U5fsXSrVUvyfs6nHgWsCIQDTArZ0D9nQ10FqLyCZhIRfdC8bWifBI5cZFo8Eo0L5Og==","MIICjDCCAjKgAwIBAgIJANM6WtM0aSQ7MAoGCCqGSM49BAMCMEcxCzAJBgNVBAYTAkdCMR8wHQYDVQQKDBZUcnVzdEFzaWEgVGVjaG5vbG9naWVzMRcwFQYDVQQDDA5UcnVzdEFzaWEgUm9vdDAeFw0yNjEyMjQwMzIwMjBaFw00NjEyMTkwMzIwMjBaMEcxCzAJBgNVBAYTAkdCMR8wHQYDVQQKDBZUcnVzdEFzaWEgVGVjaG5vbG9naWVzMRcwFQYDVQQDDA5UcnVzdEFzaWEgUm9vdDCCAUswggEDBgcqhkjOPQIBMIH3AgEBMCwGByqGSM49AQECIQD/////AAAAAQAAAAAAAAAAAAAAAP///////////////zBbBCD/////AAAAAQAAAAAAAAAAAAAAAP///////////////AQgWsY12Ko6k+ez671VdpiGvGUdBrDMU7D2O848PifSYEsDFQDEnTYIhucEk2pmeOETnSa3gZ9+kARBBGsX0fLhLEJH+Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT+NC4v4af5uO5+tKfA+eFivOM1drMV7Oy7ZAaDe/UfUCIQD/////AAAAAP//////////vOb6racXnoTzucrC/GMlUQIBAQNCAATcdl38CquqN8q1gBqjxnEvLue8n+casqX0M5+jG5nVCo9LEIBCbW9SK6S+g7/dUDTrP/szTBP+GPiGXsFzdxL3oxMwETAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0gAMEUCIQDQ3oh3vX8NJUwJHA5pOkTIJZ2ioYtjfWPZSmOhmqUiegIgMMLwNcQbrm0i2VBow/L+L81Sw/wOhMN4zpRVsOS9Xfs="]
    ]
    private func trust(_ name:String) throws -> SecTrust {
        let list = try XCTUnwrap(Self.chains[name]).map { SecCertificateCreateWithData(nil,Data(base64Encoded:$0)! as CFData)! }
        var made:SecTrust?
        SecTrustCreateWithCertificates(list as CFArray,SecPolicyCreateSSL(true,"shop.test" as CFString),&made)
        let trust = try XCTUnwrap(made)
        SecTrustSetAnchorCertificates(trust,[list[2]] as CFArray)
        return trust
    }
    private func live() throws { try XCTSkipUnless(ProcessInfo.processInfo.environment["GUARD_LIVE"] == "1","Opt-in: uses the network") }

    func testWallNames() {
        let wall = Wall.shared
        XCTAssertGreaterThan(wall.trees.count,1400)
        for host in ["cn.bing.com","api.bing.com","CN.bing.com.","www.baidu.com","qq.com","www.qq.com","www.beijing.gov.cn"] { XCTAssertTrue(wall.refuses(host),host) }
        for host in ["bing.com","www.bing.com","example.org","notbaidu.com","baidu.com.example.org","wikipedia.org","huggingface.co","api.deepseek.com","veloxity.si","duckduckgo.com",""] { XCTAssertFalse(wall.refuses(host),host) }
    }
    func testWallNetworks() {
        let wall = Wall(text:"10.1.0.0/16\n10.3.0.0/24\n2400:da00::/32\n=a.test\n.b.test\n")
        for ip in ["10.1.0.0","10.1.255.255","10.3.0.9","2400:da00::1","::ffff:10.1.2.3","64:ff9b::a01:203","[2400:da00::2]"] { XCTAssertTrue(wall.refuses(ip),ip) }
        for ip in ["10.0.255.255","10.2.0.0","10.3.1.0","2400:da01::1","9.9.9.9"] { XCTAssertFalse(wall.refuses(ip),ip) }
        XCTAssertTrue(wall.refuses("a.test")); XCTAssertFalse(wall.refuses("x.a.test"))
        XCTAssertTrue(wall.refuses("b.test")); XCTAssertTrue(wall.refuses("x.y.b.test"))
        XCTAssertTrue(Wall.shared.refuses("180.76.76.76"),"Baidu")
        XCTAssertFalse(Wall.shared.refuses("1.1.1.1"))
    }
    func testCertificates() throws {
        // A Chinese shop with a certificate from elsewhere is fine. What counts is who signed.
        XCTAssertEqual(Certificates.verdict(try trust("fine")),.fine)
        guard case .chinese = Certificates.verdict(try trust("inter")) else { return XCTFail("A Chinese authority in the middle passed") }
        guard case .chinese = Certificates.verdict(try trust("named")) else { return XCTFail("A known Chinese authority passed") }
        let stranger = try trust("fine"); SecTrustSetAnchorCertificates(stranger,[] as CFArray)
        guard case .broken = Certificates.verdict(stranger) else { return XCTFail("An unknown authority passed") }
    }
    @MainActor func testOldSettingsKeepProtection() throws {
        let set = try JSONDecoder().decode(BrowserSettings.self,from:Data(#"{"mode":"read"}"#.utf8))
        XCTAssertTrue(set.shield && set.calm && set.unshielded.isEmpty)
        XCTAssertFalse(set.allows(URL(string:"https://www.baidu.com/s?wd=a")!))
        XCTAssertEqual(BrowserPage.secured(URL(string:"http://example.org/a?b=1")!).absoluteString,"https://example.org/a?b=1")
        XCTAssertEqual(BrowserPage.secured(BrowserEngine.startpageOnion.home).scheme,"http")
    }
    @MainActor func testListsCompile() async {
        let start = ContinuousClock.now
        for part in Shield.Part.allCases { let list = await Shield.shared.list(part); XCTAssertNotNil(list,part.rawValue) }
        print("GUARD lists ready in",ContinuousClock.now - start)
        XCTAssertNotNil(Shield.day)
    }
    /// The gate asks for its word, and refuses the wall before anything leaves.
    func testGateRefuses() async throws {
        let open = await NetGate.shared.open(); XCTAssertTrue(open)
        let session = try await NetGate.shared.session()
        do { _ = try await session.data(from:URL(string:"https://180.76.76.76/")!); XCTFail("Reached a refused network") } catch {}
        XCTAssertEqual(Refusals.shared.reason("180.76.76.76"),.wall)
        let set = URLSessionConfiguration.ephemeral
        var proxy = NetGate.shared.proxies(for:"x",tor:false)[0]; proxy.applyCredential(username:"d.x",password:"wrong"); set.proxyConfigurations = [proxy]
        do { _ = try await URLSession(configuration:set).data(from:URL(string:"https://example.com/")!); XCTFail("The gate let a stranger in") } catch {}
    }

    // MARK: On the real network

    @MainActor private func page(_ change:(inout BrowserSettings)->Void = { _ in }) async -> BrowserPage {
        await NetGate.shared.open()
        let store = WKWebsiteDataStore.nonPersistent()
        store.proxyConfigurations = NetGate.shared.proxies(for:"test",tor:false)
        let page = BrowserPage(id:1,configuration:BrowserPage.configuration(store))
        var set = BrowserSettings(); change(&set)
        page.settings = { set }
        return page
    }
    @MainActor private func fault(_ address:String) async -> String {
        let page = await page(); defer { page.close() }
        do { try await page.open(URL(string:address)!,seconds:20); return "" } catch { return "\(error)" }
    }
    @MainActor func testLivePages() async throws {
        try live()
        let page = await page(); defer { page.close() }
        try await page.open(URL(string:"http://example.com/")!)
        XCTAssertEqual(page.view.url?.scheme,"https"); XCTAssertEqual(page.view.title,"Example Domain")
        let calls = try await page.view.evaluateJavaScript("typeof RTCPeerConnection") as? String
        XCTAssertEqual(calls,"undefined")
        for (address,word) in [("https://expired.badssl.com/","not valid"),("https://self-signed.badssl.com/","not valid"),("https://wrong.host.badssl.com/","not valid"),("https://www.baidu.com/","never opened"),("https://180.76.76.76/","never opened")] {
            let said = await fault(address); print("GUARD",address,said); XCTAssertTrue(said.contains(word),address + ": " + said)
        }
    }
    @MainActor func testLiveShield() async throws {
        try live()
        let ask = "try{await fetch(u,{mode:'no-cors'});return 'came'}catch{return 'stayed'}"
        let on = await page(), off = await page { $0.unshielded = ["example.com"] }
        defer { on.close(); off.close() }
        try await on.open(URL(string:"https://example.com/")!); try await off.open(URL(string:"https://example.com/")!)
        for address in ["https://securepubads.g.doubleclick.net/tag/js/gpt.js","https://www.google-analytics.com/analytics.js","https://connect.facebook.net/en_US/fbevents.js"] {
            let a = try await on.view.callAsyncJavaScript(ask,arguments:["u":address],contentWorld:.page) as? String
            let b = try await off.view.callAsyncJavaScript(ask,arguments:["u":address],contentWorld:.page) as? String
            print("GUARD",address,a ?? "",b ?? ""); XCTAssertEqual(a,"stayed",address); XCTAssertEqual(b,"came",address)
        }
        let walled = try await off.view.callAsyncJavaScript(ask,arguments:["u":"https://hm.baidu.com/hm.js"],contentWorld:.page) as? String
        XCTAssertEqual(walled,"stayed","The wall holds inside pages, also where blocking is off")
        let box = "const d=document.createElement('ins');d.className='adsbygoogle';d.textContent='ad';document.body.append(d);await new Promise(r=>setTimeout(r,200));return getComputedStyle(d).display"
        let hidden = try await on.view.callAsyncJavaScript(box,arguments:[:],contentWorld:.page) as? String
        let shown = try await off.view.callAsyncJavaScript(box,arguments:[:],contentWorld:.page) as? String
        XCTAssertEqual(hidden,"none"); XCTAssertNotEqual(shown,"none")
    }
    func testLiveSession() async throws {
        try live()
        let (_,fine) = try await URLSession.guarded.data(from:URL(string:"https://huggingface.co/robots.txt")!)
        XCTAssertEqual((fine as? HTTPURLResponse)?.statusCode,200)
        for address in ["https://expired.badssl.com/","http://example.com/","https://www.baidu.com/"] {
            do { _ = try await URLSession.guarded.data(from:URL(string:address)!); XCTFail(address) } catch { print("GUARD session",address,(error as NSError).code) }
        }
    }
    /// Real sites whose certificates come from Chinese authorities. The network wall is set aside, so the certificate alone decides.
    func testLiveChineseAuthorities() async throws {
        try live()
        var seen = 0
        for host in (ProcessInfo.processInfo.environment["GUARD_HOSTS"] ?? "").split(separator:",").map(String.init) {
            let line = NWConnection(host:.init(host),port:443,using:{
                let tls = NWProtocolTLS.Options()
                sec_protocol_options_set_verify_block(tls.securityProtocolOptions,{ _,trust,done in
                    let verdict = Certificates.verdict(sec_trust_copy_ref(trust).takeRetainedValue()); print("GUARD",host,verdict); if case .chinese = verdict { seen += 1 }; done(false)
                },.global())
                return NWParameters(tls:tls)
            }())
            line.start(queue:.global()); try await Task.sleep(for:.seconds(4)); line.cancel()
        }
        print("GUARD chinese",seen)
    }
    @MainActor func testLiveTor() async throws {
        try live()
        let start = ContinuousClock.now
        try await TorLink.shared.connect { print("GUARD tor",$0) }
        print("GUARD tor ready in",ContinuousClock.now - start)
        let session = try await TorLink.shared.session(for:"test")
        let (data,_) = try await session.data(from:URL(string:"https://check.torproject.org/api/ip")!)
        XCTAssertTrue(String(decoding:data,as:UTF8.self).contains(#""IsTor":true"#),String(decoding:data,as:UTF8.self))
        let store = WKWebsiteDataStore.nonPersistent()
        store.proxyConfigurations = NetGate.shared.proxies(for:"onion",tor:true)
        let page = BrowserPage(id:1,configuration:BrowserPage.configuration(store,tor:true)); defer { page.close() }
        for engine in [BrowserEngine.duckduckgoOnion,.startpageOnion,.duckduckgoHTML] {
            do { try await page.open(engine.address(for:"tor project"),seconds:60); let text = try await page.view.evaluateJavaScript("document.body.innerText") as? String ?? ""; print("GUARD",engine.name,page.view.url?.host() ?? "",text.count,text.prefix(160).replacingOccurrences(of:"\n",with:" ")); XCTAssertGreaterThan(text.count,200,engine.name) }
            catch { XCTFail("\(engine.name): \(error)") }
        }
        do { try await page.open(URL(string:"https://www.sina.com.cn/")!); XCTFail("The wall holds inside Tor too") } catch {}
    }
}

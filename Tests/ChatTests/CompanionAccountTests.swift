import CryptoKit
import XCTest
@testable import Veloxity

/// Protocol tests against a local stand-in. They prove the client's half of
/// the contract. Only a person's own sign-in can prove a plan is billed.
@MainActor final class CompanionAccountTests: XCTestCase {
    override func setUp() async throws {
        // "Only on this device" outranks a plan. Another test, or someone using the simulator, may have left it on.
        let defaults = UserDefaults.standard, original = defaults.string(forKey: "inferencePolicy")
        defaults.set("automatic", forKey: "inferencePolicy")
        addTeardownBlock { UserDefaults.standard.set(original, forKey: "inferencePolicy") }
    }
    final class Vault: CompanionVault {
        var data: Data?
        func read() -> Data? { data }
        func write(_ data: Data?) -> Bool { self.data = data; return true }
    }
    final class Browser: CompanionBrowser {
        var page: URLComponents?
        var answer: ([String: String]) -> [String: String] = { $0 }
        func authorize(path: String, page: (String) throws -> URL) async throws -> [String: String] {
            let url = try page("http://127.0.0.1:50123" + path)
            self.page = URLComponents(url: url, resolvingAgainstBaseURL: false)
            return answer(query)
        }
        var query: [String: String] { Dictionary(uniqueKeysWithValues: (page?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) }
    }
    actor Plan: CompanionSubscription {
        nonisolated let service: CompanionService
        var renewals = 0, replies: [String] = [], revoked = 0
        var offered: [CompanionModelChoice] = [.init(id: "a", name: "A"), .init(id: "b", name: "B")]
        var failures: [CompanionAccountError] = []
        var confirms = true, hold = false
        init(_ service: CompanionService = .chatGPT) { self.service = service }
        func set(offered: [CompanionModelChoice]) { self.offered = offered }
        func set(failures: [CompanionAccountError]) { self.failures = failures }
        func set(confirms: Bool) { self.confirms = confirms }
        func set(hold: Bool) { self.hold = hold }
        @MainActor func signIn(previous: CompanionGrant?, browser: any CompanionBrowser) async throws -> CompanionGrant {
            CompanionGrant(access: "t0", refresh: "r0", client: previous?.client ?? "issued", label: "someone")
        }
        func models(_ grant: CompanionGrant) async throws -> [CompanionModelChoice] { offered }
        func reply(_ turn: CompanionTurn, grant: CompanionGrant, progress: @escaping @Sendable (String) async -> Void) async throws -> String {
            replies.append(grant.access + " " + turn.model)
            if !failures.isEmpty { throw failures.removeFirst() }
            await progress("Hel")
            while hold { try await Task.sleep(for: .milliseconds(10)) }
            await progress("Hello")
            return "Hello"
        }
        func renew(_ grant: CompanionGrant) async throws -> CompanionGrant {
            renewals += 1
            try await Task.sleep(for: .milliseconds(40))
            var next = grant; next.access = "t\(renewals)"; next.refresh = "r\(renewals)"; next.expires = nil
            return next
        }
        func revoke(_ grant: CompanionGrant) async -> Bool { revoked += 1; return confirms }
    }

    private func wait(_ text: String, _ check: () async -> Bool) async {
        for _ in 0..<300 { if await check() { return }; try? await Task.sleep(for: .milliseconds(10)) }
        XCTFail(text)
    }
    private func linked(_ plan: Plan, _ vault: Vault) async -> CompanionAccounts {
        let accounts = CompanionAccounts(store: vault) { _ in plan }
        accounts.connect(plan.service, browser: Browser())
        await wait("link") { accounts.link != nil && accounts.connecting == nil }
        return accounts
    }
    private func ask(_ accounts: CompanionAccounts) async throws -> String {
        try await accounts.reply("You are her.", "Hi", [], nil) { _ in }
    }

    func testALinkSurvivesRelaunchAndDisconnectRemovesEveryToken() async throws {
        let plan = Plan(), vault = Vault(), accounts = await linked(plan, vault)
        accounts.choose(.init(id: "b", name: "B"))
        accounts.choose(.init(id: "not offered", name: "C"))
        XCTAssertEqual(CompanionAccounts(store: vault) { _ in plan }.link?.model.id, "b")
        let reply = try await ask(accounts)
        XCTAssertEqual(reply, "Hello")
        await accounts.disconnect()
        XCTAssertNil(accounts.link)
        let stored = String(decoding: try XCTUnwrap(vault.data), as: UTF8.self)
        XCTAssertFalse(stored.contains("t0") || stored.contains("r0") || stored.contains("someone"))
        XCTAssertTrue(stored.contains("issued"), "The issued client is reused, so a return never registers twice")
        do { _ = try await ask(accounts); XCTFail("A disconnected plan answered") } catch {}
        let count = await plan.revoked
        XCTAssertEqual(count, 1)
    }

    func testASignInWithoutUsableModelsIsNotAConnection() async {
        let plan = Plan(), accounts = CompanionAccounts(store: Vault()) { _ in plan }
        await plan.set(offered: [])
        accounts.connect(.chatGPT, browser: Browser())
        await wait("issue") { accounts.issue != nil && accounts.connecting == nil }
        XCTAssertNil(accounts.link)
    }

    func testAModelThatLeavesThePlanIsNotKept() async {
        let plan = Plan(), accounts = await linked(plan, Vault())
        accounts.choose(.init(id: "b", name: "B"))
        await plan.set(offered: [.init(id: "a", name: "A")])
        await accounts.refresh()
        XCTAssertEqual(accounts.link?.model.id, "a")
    }

    func testConcurrentTurnsShareOneRenewal() async throws {
        let plan = Plan(), accounts = await linked(plan, Vault())
        await plan.set(failures: [.signInAgain, .signInAgain])
        async let first = ask(accounts)
        async let second = ask(accounts)
        _ = try await (first, second)
        let count = await plan.renewals
        XCTAssertEqual(count, 1)
        XCTAssertEqual(accounts.link?.grant.refresh, "r1")
    }

    func testALimitIsReportedAndNeverRetried() async {
        let plan = Plan(), accounts = await linked(plan, Vault())
        await plan.set(failures: [.limitReached])
        do { _ = try await ask(accounts); XCTFail() } catch { XCTAssertEqual(error as? CompanionAccountError, .limitReached) }
        let count = await plan.replies.count
        XCTAssertEqual(count, 1)
        XCTAssertTrue(accounts.message(for: .limitReached)?.contains("ChatGPT") == true)
    }

    func testDisconnectingMidReplyDropsTheAnswer() async {
        let plan = Plan(), accounts = await linked(plan, Vault())
        await plan.set(hold: true)
        var heard: [String] = []
        let turn = Task { try await accounts.reply("", "Hi", [], nil) { heard.append($0) } }
        await wait("partial") { !heard.isEmpty }
        await accounts.disconnect()
        await plan.set(hold: false)
        do { _ = try await turn.value; XCTFail("Late answer delivered") } catch {}
        XCTAssertEqual(heard, ["Hel"])
    }

    func testAnUnconfirmedSignOutTellsThePerson() async {
        let plan = Plan(), accounts = await linked(plan, Vault())
        await plan.set(confirms: false)
        await accounts.disconnect()
        XCTAssertNil(accounts.link)
        XCTAssertTrue(accounts.issue?.contains("ChatGPT") == true)
    }

    /// The whole route: local, linked, then local again, with Chat and Voice untouched.
    func testLinkingAndDisconnectingOnlyMovesCompanion() async throws {
        let plan = Plan(), accounts = CompanionAccounts(store: Vault()) { _ in plan }
        CompanionExperience.accountStore = accounts
        defer { CompanionExperience.accountStore = nil }
        let provider = CustomProvider.selected, policy = IntelligencePolicy.current
        let m = CompanionExperience(persona: .init(), deviceReply: nil, remote: nil, localAllowed: true)
        XCTAssertFalse(m.online || m.offersOnline)
        accounts.connect(.chatGPT, browser: Browser())
        await wait("online") { m.online }
        XCTAssertTrue(m.offersOnline && m.offersLocal)
        XCTAssertEqual(CustomProvider.selected, provider)
        XCTAssertEqual(IntelligencePolicy.current, policy)
        await accounts.disconnect()
        await wait("local") { !m.online }
        XCTAssertFalse(m.offersOnline)
    }

    func testXytheraCanAnswerWithoutSigningOutOfThePlan() async throws {
        let box = try XCTUnwrap(UserDefaults(suiteName: "account.tests")), plan = Plan()
        box.removePersistentDomain(forName: "account.tests")
        let accounts = CompanionAccounts(store: Vault(), defaults: box) { _ in plan }
        CompanionExperience.accountStore = accounts
        defer { CompanionExperience.accountStore = nil }
        let m = CompanionExperience(persona: .init(), deviceReply: nil, remote: nil, localAllowed: true)
        accounts.prefer(plan: false)
        XCTAssertTrue(accounts.prefersPlan, "Nothing to choose before a plan is connected")
        accounts.connect(.chatGPT, browser: Browser())
        await wait("plan") { m.online }
        accounts.prefer(plan: false)
        await wait("xythera") { !m.online }
        XCTAssertNotNil(accounts.link)
        XCTAssertNil(accounts.active)
        do { _ = try await ask(accounts); XCTFail("A resting plan must not be spent") } catch {}
        accounts.prefer(plan: true)
        await wait("plan again") { m.online }
        let revoked = await plan.revoked
        XCTAssertEqual(revoked, 0)
    }

    func testServicesWithoutPermissionOfferNoSignIn() {
        for service in [CompanionService.claude, .gemini, .grok, .copilot, .perplexity, .mistral] {
            XCTAssertNotEqual(service.access, .ready)
            XCTAssertNil(service.plan)
        }
        let local = CompanionAccounts(store: Vault())
        local.connect(.claude, browser: Browser())
        XCTAssertNil(local.connecting)
    }

    // MARK: - Wire format

    final class Wire: URLProtocol, @unchecked Sendable {
        struct Call { let url: URL, body: String, token: String? }
        nonisolated(unsafe) static var calls: [Call] = []
        nonisolated(unsafe) static var answer: (URLRequest, String) -> (Int, String) = { _, _ in (404, "{}") }
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            var body = Data()
            if let stream = request.httpBodyStream {
                stream.open(); var buffer = [UInt8](repeating: 0, count: 4096)
                while case let n = stream.read(&buffer, maxLength: 4096), n > 0 { body.append(contentsOf: buffer[..<n]) }
            }
            let text = String(decoding: body, as: UTF8.self)
            Self.calls.append(.init(url: request.url!, body: text, token: request.value(forHTTPHeaderField: "Authorization")))
            let (status, reply) = Self.answer(request, text)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                headerFields: ["Content-Type": reply.hasPrefix("data:") ? "text/event-stream" : "application/json"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(reply.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
        static func transport() -> CompanionTransport {
            calls = []
            let value = CompanionTransport.configuration
            value.protocolClasses = [Wire.self]
            return CompanionTransport(session: URLSession(configuration: value))
        }
    }

    private func signed(_ claims: [String: Any]) throws -> (jwt: String, keys: [[String: Any]]) {
        let key = try XCTUnwrap(SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil))
        let der = try XCTUnwrap(SecKeyCopyExternalRepresentation(try XCTUnwrap(SecKeyCopyPublicKey(key)), nil) as Data?)
        // PKCS#1: SEQUENCE(4) INTEGER(4) 00 n[256] INTEGER(2) e[3]
        let n = der[9..<265], e = der.suffix(3)
        let head = try JSONSerialization.data(withJSONObject: ["alg": "RS256", "kid": "k1"]).base64URL
        let body = try JSONSerialization.data(withJSONObject: claims).base64URL
        let mark = try XCTUnwrap(SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data((head + "." + body).utf8) as CFData, nil) as Data?)
        return (head + "." + body + "." + mark.base64URL, [["kid": "k1", "kty": "RSA", "n": Data(n).base64URL, "e": Data(e).base64URL]])
    }

    func testIdentityTokensAreCheckedInFull() throws {
        let good: [String: Any] = ["iss": "https://auth.openai.com", "aud": "client", "nonce": "n", "sub": "me",
                                   "exp": Date.now.timeIntervalSince1970 + 60]
        let (jwt, keys) = try signed(good)
        XCTAssertEqual(try ChatGPTPlan.claims(jwt, keys: keys, client: "client", nonce: "n")["sub"] as? String, "me")
        XCTAssertThrowsError(try ChatGPTPlan.claims(jwt, keys: keys, client: "other", nonce: "n"))
        XCTAssertThrowsError(try ChatGPTPlan.claims(jwt, keys: keys, client: "client", nonce: "replayed"))
        XCTAssertThrowsError(try ChatGPTPlan.claims(jwt, keys: keys, client: "client", nonce: "n", now: .now.addingTimeInterval(120)))
        var parts = jwt.split(separator: ".").map(String.init)
        parts[1] = try JSONSerialization.data(withJSONObject: good.merging(["sub": "you"]) { $1 }).base64URL
        XCTAssertThrowsError(try ChatGPTPlan.claims(parts.joined(separator: "."), keys: keys, client: "client", nonce: "n"))
    }

    func testChatGPTRegistrationExchangeAndScope() async throws {
        let browser = Browser()
        browser.answer = { ["code": "c", "state": $0["state"]!, "client_id": "issued-1"] }
        var identity = (jwt: "", keys: [[String: Any]]()), scope = "openid chatgpt.tokens.use.direct"
        let plan = ChatGPTPlan(transport: Wire.transport())
        Wire.answer = { request, _ in
            if request.url!.path.hasSuffix("jwks.json") {
                return (200, String(decoding: try! JSONSerialization.data(withJSONObject: ["keys": identity.keys]), as: UTF8.self))
            }
            return (200, #"{"access_token":"A","refresh_token":"R","expires_in":3600,"scope":"\#(scope)","id_token":"\#(identity.jwt)"}"#)
        }
        browser.answer = { query in
            identity = try! self.signed(["iss": "https://auth.openai.com", "aud": "issued-1", "nonce": query["nonce"]!, "sub": "me",
                                         "email": "a@example.com", "exp": Date.now.timeIntervalSince1970 + 60])
            return ["code": "c", "state": query["state"]!, "client_id": "issued-1"]
        }
        let grant = try await plan.signIn(previous: nil, browser: browser)
        XCTAssertEqual(browser.query["client_id"], ChatGPTPlan.dynamicClient)
        XCTAssertEqual(browser.query["resource"], "https://api.openai.com/v1")
        XCTAssertTrue(browser.query["redirect_uri"]!.hasPrefix("http://127.0.0.1:"))
        XCTAssertEqual([grant.client, grant.subject, grant.refresh], ["issued-1", "me", "R"])
        let form = Dictionary(uniqueKeysWithValues: Wire.calls[0].body.split(separator: "&").map { $0.split(separator: "=").map(String.init) }.map { ($0[0], $0[1]) })
        XCTAssertEqual(Data(SHA256.hash(data: Data(form["code_verifier"]!.utf8))).base64URL, browser.query["code_challenge"])
        XCTAssertEqual(form["client_id"], "issued-1")

        // Returning: the issued client is reused and the registration hint is omitted.
        _ = try await plan.signIn(previous: grant, browser: browser)
        XCTAssertEqual(browser.query["client_id"], "issued-1")
        XCTAssertNil(browser.query["agent_name_hint"])
        XCTAssertNotNil(browser.query["id_token_hint"])

        // Signing in without sharing the plan is not enough.
        scope = "openid email"
        do { _ = try await plan.signIn(previous: nil, browser: browser); XCTFail() }
        catch { XCTAssertEqual(error as? CompanionAccountError, .declined) }
        browser.answer = { _ in ["code": "c", "state": "forged", "client_id": "issued-1"] }
        do { _ = try await plan.signIn(previous: nil, browser: browser); XCTFail() }
        catch { XCTAssertEqual(error as? CompanionAccountError, .failed) }
    }

    func testChatGPTModelsStreamingAndLimits() async throws {
        let plan = ChatGPTPlan(transport: Wire.transport()), grant = CompanionGrant(access: "A", client: "c")
        Wire.answer = { _, _ in (200, #"{"models":[{"slug":"one","display_name":"One","visibility":"list"},{"slug":"hid","visibility":"hide"}]}"#) }
        let models = try await plan.models(grant)
        XCTAssertEqual(models, [.init(id: "one", name: "One")])
        let turn = CompanionTurn(model: "one", instruction: "Her.", history: ["User: a", "Assistant: b"], text: "c", image: nil)
        let delta = #"data: {"type":"response.output_text.delta","delta":"Hi"}"# + "\n\n"
        Wire.answer = { _, _ in (200, delta + #"data: {"type":"response.completed"}"# + "\n\n") }
        let text = try await plan.reply(turn, grant: grant) { _ in }
        XCTAssertEqual(text, "Hi")
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Wire.calls.last!.body.utf8)) as? [String: Any])
        XCTAssertEqual(sent["store"] as? Bool, false)
        XCTAssertEqual((sent["input"] as? [[String: Any]])?.compactMap { $0["content"] as? String }, ["a", "b", "c"])
        XCTAssertEqual(Wire.calls.last?.token, "Bearer A")
        // A cut stream, and a limit that arrives after streaming began.
        for (tail, expected) in [("", CompanionAccountError.failed),
            (#"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}"# + "\n\n", .limitReached)] {
            Wire.answer = { _, _ in (200, delta + tail) }
            do { _ = try await plan.reply(turn, grant: grant) { _ in }; XCTFail() }
            catch { XCTAssertEqual(error as? CompanionAccountError, expected) }
        }
    }

    func testPoeSignsInWithPKCEAndSpendsPoints() async throws {
        let browser = Browser(), plan = PoePlan(transport: Wire.transport(), client: "registered")
        browser.answer = { ["code": "c", "state": $0["state"]!] }
        Wire.answer = { _, _ in (200, #"{"api_key":"K","api_key_expires_in":3600}"#) }
        let grant = try await plan.signIn(previous: nil, browser: browser)
        XCTAssertEqual(browser.query["scope"], "apikey:create")
        XCTAssertEqual(grant.access, "K")
        let turn = CompanionTurn(model: "m", instruction: "Her.", history: [], text: "c", image: nil)
        Wire.answer = { _, _ in (200, #"data: {"choices":[{"delta":{"content":"Yo"}}]}"# + "\n\n" + #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"# + "\n\ndata: [DONE]\n\n") }
        let text = try await plan.reply(turn, grant: grant) { _ in }
        XCTAssertEqual(text, "Yo")
        Wire.answer = { _, _ in (402, "{}") }
        do { _ = try await plan.reply(turn, grant: grant) { _ in }; XCTFail() }
        catch { XCTAssertEqual(error as? CompanionAccountError, .limitReached) }
    }

    func testTheLoopbackListenerTakesOneMatchingCallback() async throws {
        let server = CompanionCallbackServer(path: "/auth/callback")
        let port = try await server.start()
        let stray = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/favicon.ico")!).1 as? HTTPURLResponse
        XCTAssertEqual(stray?.statusCode, 404)
        let page = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/auth/callback?code=a%2Bb&state=s")!).1 as? HTTPURLResponse
        XCTAssertEqual(page?.statusCode, 200)
        let answer = try await server.result()
        XCTAssertEqual(answer, ["code": "a+b", "state": "s"])
        server.stop()
        let idle = CompanionCallbackServer(path: "/auth/callback")
        _ = try await idle.start()
        idle.cancel()
        do { _ = try await idle.result(); XCTFail() } catch { XCTAssertEqual(error as? CompanionAccountError, .cancelled) }
        idle.stop()
    }
}

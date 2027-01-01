import UIKit
import WebKit

/// How wide the page believes its screen is.
enum PreviewSize:Codable,Equatable {
    case fit, phone, tablet, desktop, custom(Int,Int)
    static let range = 240...2560
    var size:CGSize? {
        switch self {
        case .fit: nil
        case .phone: CGSize(width:390,height:844)
        case .tablet: CGSize(width:820,height:1180)
        case .desktop: CGSize(width:1440,height:900)
        case .custom(let wide,let high): CGSize(width:min(Self.range.upperBound,max(Self.range.lowerBound,wide)),height:min(Self.range.upperBound,max(Self.range.lowerBound,high)))
        }
    }
    var title:String { switch self { case .fit: "This screen"; case .phone: "Phone"; case .tablet: "Tablet"; case .desktop: "Desktop"; case .custom: "Own size" } }
    var icon:String { switch self { case .fit: "viewfinder"; case .phone: "iphone"; case .tablet: "ipad"; case .desktop: "desktopcomputer"; case .custom: "arrow.left.arrow.right" } }
    init?(word:String) {
        switch word.lowercased() {
        case "fit","screen": self = .fit
        case "phone","mobile": self = .phone
        case "tablet": self = .tablet
        case "desktop": self = .desktop
        default:
            let parts = word.lowercased().split(separator:"x").compactMap { Int($0.trimmingCharacters(in:.whitespaces)) }
            guard let wide = parts.first, Self.range.contains(wide), parts.count == 1 || parts.count == 2 && Self.range.contains(parts[1]) else { return nil }
            self = .custom(wide,parts.count == 2 ? parts[1] : 800)
        }
    }
}

/// Something the page itself wants to know from the person.
struct PreviewAsk { enum Kind { case tell, confirm, write(String), sign }; let kind:Kind, text:String }

/// One page from a server on the computer, drawn by this device. The address inside is the same address here, so nothing
/// lies between the page and its server: what the page does with sockets and streams simply works.
@MainActor final class PreviewPage:NSObject,ObservableObject,Identifiable {
    let id = UUID(), computer:UUID, view:WKWebView, record = PageRecord()
    /// The window it is shown in. Nothing means the app itself.
    var place:UUID?
    @Published private(set) var url:URL
    @Published private(set) var title = ""
    @Published private(set) var progress = 0.0
    @Published private(set) var loading = false
    @Published private(set) var back = false
    @Published private(set) var forward = false
    /// Why there is nothing to see.
    @Published private(set) var fault:String?
    @Published var size = PreviewSize.fit { didSet { if size != oldValue { mode() } } }
    @Published var look = UIUserInterfaceStyle.unspecified { didSet { view.overrideUserInterfaceStyle = look } }
    /// The element the person or a Dot points at.
    @Published var chosen:[String:Any]?
    var opens:((URL)->WKWebView?)?, asks:((PreviewAsk) async->String?)?, saved:((URL)->Void)?, outside:((URL)->Void)?, closes:(()->Void)?
    private var watch:[NSKeyValueObservation] = [], fetching:[ObjectIdentifier:URL] = [:], tries = 0, wide = false

    static let world = WKContentWorld.world(name:"dot.preview")
    static func local(_ host:String?) -> Bool {
        guard let host = host?.lowercased().trimmingCharacters(in:CharacterSet(charactersIn:"[]")) else { return false }
        return host == "localhost" || host.hasSuffix(".localhost") || host == "::1" || host.hasPrefix("127.") && host.split(separator:".").count == 4 && host.allSatisfy { $0.isNumber || $0 == "." }
    }
    var port:Int { url.port ?? (url.scheme == "https" ? 443 : 80) }
    /// What stands in the address bar: the place without what everybody knows.
    var short:String { let text = url.absoluteString; return (text.hasPrefix("http://") ? String(text.dropFirst(7)) : text).trimmingSuffix("/") }

    init(_ url:URL,_ computer:UUID,_ given:WKWebViewConfiguration? = nil) {
        self.url = url; self.computer = computer
        let set = given ?? WKWebViewConfiguration()
        if given == nil {
            // Each computer has cookies and storage of its own, away from the browser and from the other computers.
            set.websiteDataStore = WKWebsiteDataStore(forIdentifier:computer)
            set.allowsInlineMediaPlayback = true
            set.preferences.isElementFullscreenEnabled = true
            set.preferences.javaScriptCanOpenWindowsAutomatically = false
        }
        // A window that the page opened shares everything with it but the listener.
        set.userContentController = WKUserContentController()
        view = WKWebView(frame:CGRect(x:0,y:0,width:390,height:844),configuration:set)
        super.init()
        set.userContentController.addUserScript(WKUserScript(source:PageScript.watch,injectionTime:.atDocumentStart,forMainFrameOnly:false,in:.page))
        view.configuration.userContentController.add(Ear(self),contentWorld:.page,name:"dotPreview")
        view.navigationDelegate = self; view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        view.isInspectable = true
        view.isFindInteractionEnabled = true
        view.accessibilityIdentifier = "preview.page"
        watch = [
            view.observe(\.title) { [weak self] web,_ in MainActor.assumeIsolated { self?.title = web.title ?? "" } },
            view.observe(\.url) { [weak self] web,_ in MainActor.assumeIsolated { if let url = web.url, url.scheme != "about" { self?.url = url } } },
            view.observe(\.estimatedProgress) { [weak self] web,_ in MainActor.assumeIsolated { self?.progress = web.estimatedProgress } },
            view.observe(\.isLoading) { [weak self] web,_ in MainActor.assumeIsolated { self?.loading = web.isLoading } },
            // What is around the page takes its colour, also after a change of the look.
            view.observe(\.underPageBackgroundColor) { [weak self] _,_ in MainActor.assumeIsolated { self?.objectWillChange.send() } },
            view.observe(\.canGoBack) { [weak self] web,_ in MainActor.assumeIsolated { self?.back = web.canGoBack } },
            view.observe(\.canGoForward) { [weak self] web,_ in MainActor.assumeIsolated { self?.forward = web.canGoForward } }
        ]
    }
    /// The page would otherwise be kept alive by its own listener.
    private final class Ear:NSObject,WKScriptMessageHandler {
        weak var page:PreviewPage?
        init(_ page:PreviewPage) { self.page = page }
        func userContentController(_ controller:WKUserContentController,didReceive message:WKScriptMessage) { guard PreviewPage.local(message.frameInfo.securityOrigin.host) else { return }; page?.record.take(message.body) }
    }
    func end() {
        watch = []; view.stopLoading(); view.navigationDelegate = nil; view.uiDelegate = nil
        view.configuration.userContentController.removeAllScriptMessageHandlers(); view.removeFromSuperview()
    }

    // MARK: Going places

    func go(_ next:URL) { fault = nil; tries = 0; url = next; record.clear(); chosen = nil; view.load(URLRequest(url:next,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:90)) }
    /// What was typed: a path on this server, a port, or a whole local address.
    func go(typed text:String) -> Bool {
        let text = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let next = Self.address(text,on:url) else { return false }
        go(next); return true
    }
    static func address(_ text:String,on here:URL) -> URL? {
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("/") { return URL(string:text,relativeTo:here)?.absoluteURL }
        if let port = Int(text.hasPrefix(":") ? String(text.dropFirst()) : text), (1...65535).contains(port) { return URL(string:"http://localhost:\(port)/") }
        let whole = text.contains("://") ? text : "http://" + text
        guard var parts = URLComponents(string:whole), ["http","https"].contains(parts.scheme?.lowercased()) else { return nil }
        if ["0.0.0.0","[::]","::"].contains(parts.host) { parts.host = "localhost" }
        guard local(parts.host) else { return nil }
        if parts.path.isEmpty { parts.path = "/" }
        return parts.url
    }
    func reload() { record.clear(); chosen = nil; if fault != nil || view.url == nil { go(url) } else { fault = nil; view.reloadFromOrigin() } }
    /// Its server is there again.
    func returned() { guard fault != nil || view.url == nil else { return }; go(url) }
    func lost(_ why:String) { fault = why }
    private func mode() {
        let next = size == .desktop || (size.size?.width ?? 0) >= 1000
        // Only the kind of browser it says it is needs a new load. The width itself changes at once.
        if next != wide { wide = next; reload() }
    }

    // MARK: Looking inside

    @discardableResult func ask(_ body:String,_ input:[String:Any] = [:]) async throws -> Any? {
        do { return try await view.callAsyncJavaScript(body,arguments:input,in:nil,contentWorld:Self.world) }
        catch { throw AgentProblem("The page did not answer: " + String(((error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription).prefix(200))) }
    }
    /// Waits until it has loaded and nothing new comes for a moment. A page that never rests is used as it is.
    func settle(_ seconds:Double = 20) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        try await Task.sleep(for:.milliseconds(250))
        while .now < end {
            try Task.checkCancellation()
            if fault != nil { return }
            if !view.isLoading || view.estimatedProgress > 0.95 { break }
            try await Task.sleep(for:.milliseconds(120))
        }
        try await Task.sleep(for:.milliseconds(350))
    }
    /// What the person typed into the console. It runs as the page's own code, and the answer stands with the rest of what the page said.
    func run(_ text:String) async {
        guard !text.trimmingCharacters(in:.whitespaces).isEmpty else { return }
        func say(_ level:String,_ text:String) { record.take([["type":"console","level":level,"text":String(text.prefix(1200)),"source":"","line":0,"time":0]] as [[String:Any]]) }
        say("log","› " + text)
        let code = (try? JSONSerialization.data(withJSONObject:[text])).map { String(decoding:$0,as:UTF8.self) } ?? "[\"\"]"
        let wrapped = "(()=>{try{const v=(0,eval)(\(code)[0]);const s=typeof v==='string'?v:v instanceof Element?v.outerHTML:typeof v==='object'&&v!==null?JSON.stringify(v,null,2):String(v);return ['log',(s??String(v)).slice(0,1200)]}catch(e){return ['error',String(e)]}})()"
        if let answer = try? await view.evaluateJavaScript(wrapped) as? [String], answer.count == 2 { say(answer[0],answer[1]) } else { say("error","The page did not answer.") }
    }
    func picture() async -> UIImage? {
        let set = WKSnapshotConfiguration(); set.afterScreenUpdates = true
        return try? await view.takeSnapshot(configuration:set)
    }
    func choose(_ ref:Any?) async {
        guard let ref else { chosen = nil; _ = try? await ask(PageScript.unmark); return }
        _ = try? await ask(PageScript.mark,["ref":ref])
        chosen = (try? await ask(PageScript.inspect,["ref":ref])) as? [String:Any]
    }
}
extension String { fileprivate func trimmingSuffix(_ end:String) -> String { hasSuffix(end) ? String(dropLast(end.count)) : self } }

extension PreviewPage:WKNavigationDelegate {
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,preferences:WKWebpagePreferences) async -> (WKNavigationActionPolicy,WKWebpagePreferences) {
        // Otherwise a page that is too wide is made smaller as a whole, and nobody sees that it is too wide.
        preferences.preferredContentMode = wide ? .desktop : .mobile
        guard let next = action.request.url else { return (.cancel,preferences) }
        if action.shouldPerformDownload { return (.download,preferences) }
        // The preview shows this computer and nothing else. A way out is offered to the browser. What a page embeds is its own matter.
        if action.targetFrame?.isMainFrame != false, !["about","blob","data"].contains(next.scheme ?? ""), !Self.local(next.host()) { outside?(next); return (.cancel,preferences) }
        return (.allow,preferences)
    }
    func webView(_ webView:WKWebView,decidePolicyFor response:WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if let http = response.response as? HTTPURLResponse, http.value(forHTTPHeaderField:"Content-Disposition")?.lowercased().hasPrefix("attachment") == true { return .download }
        return response.canShowMIMEType ? .allow : .download
    }
    func webView(_ webView:WKWebView,didStartProvisionalNavigation navigation:WKNavigation!) { chosen = nil; if view.url != nil { fault = nil } }
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) { tries = 0; fault = nil }
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error) { failed(error) }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) { failed(error) }
    private func failed(_ error:Error) {
        let error = error as NSError
        // Stopped by a newer load, or turned into a download.
        guard error.code != NSURLErrorCancelled, !(error.domain == "WebKitErrorDomain" && error.code == 102) else { return }
        fault = error.localizedDescription
        // A server that has only just begun may refuse the first knock.
        guard tries < 4, [NSURLErrorCannotConnectToHost,NSURLErrorNetworkConnectionLost,NSURLErrorTimedOut].contains(error.code) else { return }
        tries += 1; let wait = Double(tries), here = url
        Task { [weak self] in try? await Task.sleep(for:.seconds(wait)); if let self, fault != nil, url == here { let was = tries; go(url); tries = was } }
    }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView) { reload() }
    /// A certificate that somebody made for their own server is fine on this device, and nowhere else.
    func webView(_ webView:WKWebView,respondTo challenge:URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition,URLCredential?) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, Self.local(challenge.protectionSpace.host), let trust = challenge.protectionSpace.serverTrust { return (.useCredential,URLCredential(trust:trust)) }
        return (.performDefaultHandling,nil)
    }
    func webView(_ webView:WKWebView,navigationAction:WKNavigationAction,didBecome download:WKDownload) { download.delegate = self }
    func webView(_ webView:WKWebView,navigationResponse:WKNavigationResponse,didBecome download:WKDownload) { download.delegate = self }
}

extension PreviewPage:WKUIDelegate {
    func webView(_ webView:WKWebView,createWebViewWith configuration:WKWebViewConfiguration,for action:WKNavigationAction,windowFeatures:WKWindowFeatures) -> WKWebView? {
        guard let next = action.request.url else { return nil }
        guard Self.local(next.host()) || next.scheme == "about" || next.scheme == "blob" || next.absoluteString.isEmpty else { outside?(next); return nil }
        return PreviewDesk.shared.child(of:self,configuration,next)
    }
    func webViewDidClose(_ webView:WKWebView) { closes?() }
    func webView(_ webView:WKWebView,runJavaScriptAlertPanelWithMessage message:String,initiatedByFrame frame:WKFrameInfo) async { _ = await asks?(PreviewAsk(kind:.tell,text:String(message.prefix(1200)))) }
    func webView(_ webView:WKWebView,runJavaScriptConfirmPanelWithMessage message:String,initiatedByFrame frame:WKFrameInfo) async -> Bool { await asks?(PreviewAsk(kind:.confirm,text:String(message.prefix(1200)))) != nil }
    func webView(_ webView:WKWebView,runJavaScriptTextInputPanelWithPrompt prompt:String,defaultText:String?,initiatedByFrame frame:WKFrameInfo) async -> String? { await asks?(PreviewAsk(kind:.write(defaultText ?? ""),text:String(prompt.prefix(1200)))) }
    func webView(_ webView:WKWebView,decideMediaCapturePermissionsFor origin:WKSecurityOrigin,initiatedBy frame:WKFrameInfo,type:WKMediaCaptureType) async -> WKPermissionDecision { .prompt }
}

extension PreviewPage:WKDownloadDelegate {
    func download(_ download:WKDownload,decideDestinationUsing response:URLResponse,suggestedFilename name:String) async -> URL? {
        let folder = FileManager.default.temporaryDirectory.appending(path:"preview/" + UUID().uuidString)
        guard (try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)) != nil else { return nil }
        let to = folder.appending(path:(name as NSString).lastPathComponent.isEmpty ? "download" : (name as NSString).lastPathComponent)
        fetching[ObjectIdentifier(download)] = to; return to
    }
    func downloadDidFinish(_ download:WKDownload) { if let file = fetching.removeValue(forKey:ObjectIdentifier(download)) { saved?(file) } }
    func download(_ download:WKDownload,didFailWithError error:Error,resumeData:Data?) { if let file = fetching.removeValue(forKey:ObjectIdentifier(download)) { try? FileManager.default.removeItem(at:file.deletingLastPathComponent()) } }
}

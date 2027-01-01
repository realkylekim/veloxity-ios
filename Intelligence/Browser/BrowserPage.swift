import PDFKit
import UIKit
import WebKit

/// One tab. It loads, waits and runs the page script, and knows nothing about who is asking.
@MainActor final class BrowserPage:NSObject,ObservableObject,Identifiable,WKNavigationDelegate,WKUIDelegate,WKDownloadDelegate {
    let id:Int
    let view:WKWebView
    @Published private(set) var title = ""
    @Published private(set) var url:URL?
    @Published private(set) var progress = 0.0
    @Published private(set) var loading = false
    /// A file the page turned out to be, already read.
    private(set) var document:(url:URL,text:[String],title:String)?
    private(set) var fault:String?
    /// Asked before every load. A reason means no.
    var permits:(URL)->String? = { _ in nil }
    var runsScripts:(URL)->Bool = { _ in true }
    var settings:()->BrowserSettings = { BrowserSettings.load() }
    var opened:((WKWebViewConfiguration,URLRequest)->WKWebView?)?
    /// Asked before a file is kept. Nil means no.
    var keeps:((_ name:String,_ from:URL?,_ size:Int64)async->URL?)?
    var saved:((URL)->Void)?
    /// A question from the page itself. The person answers, never the assistant.
    var asks:((String)async->Bool)?
    private var watch:[NSKeyValueObservation] = []
    private var fetching:[ObjectIdentifier:(target:URL,temporary:Bool)] = [:]
    private var crashed = false

    static let world = WKContentWorld.world(name:"vx")
    static let script = Bundle.main.url(forResource:"PageScript",withExtension:"js").flatMap { try? String(contentsOf:$0,encoding:.utf8) } ?? ""

    init(id:Int,configuration:WKWebViewConfiguration) {
        self.id = id
        view = WKWebView(frame:CGRect(x:0,y:0,width:402,height:760),configuration:configuration)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = false
        view.isUserInteractionEnabled = false
        view.allowsLinkPreview = false
        watch = [
            view.observe(\.title) { [weak self] web,_ in MainActor.assumeIsolated { self?.title = web.title ?? "" } },
            view.observe(\.url) { [weak self] web,_ in MainActor.assumeIsolated { if let url = web.url, url.scheme != "about" { self?.url = url } } },
            view.observe(\.estimatedProgress) { [weak self] web,_ in MainActor.assumeIsolated { self?.progress = web.estimatedProgress } },
            view.observe(\.isLoading) { [weak self] web,_ in MainActor.assumeIsolated { self?.loading = web.isLoading } }
        ]
    }
    static func configuration(_ store:WKWebsiteDataStore,tor:Bool = false) -> WKWebViewConfiguration {
        let set = WKWebViewConfiguration()
        set.websiteDataStore = store
        // Over Tor it looks like any other iPhone.
        set.applicationNameForUserAgent = "Version/27.0 Mobile/15E148 Safari/604.1" + (tor ? "" : " Veloxity")
        set.allowsInlineMediaPlayback = true
        set.mediaTypesRequiringUserActionForPlayback = .all
        set.preferences.javaScriptCanOpenWindowsAutomatically = false
        set.preferences.isFraudulentWebsiteWarningEnabled = true
        set.userContentController.addUserScript(WKUserScript(source:script,injectionTime:.atDocumentEnd,forMainFrameOnly:true,in:world))
        // Calls between browsers go past any proxy, so they could reach what is blocked and tell the real address.
        set.userContentController.addUserScript(WKUserScript(source:"for(const n of ['RTCPeerConnection','webkitRTCPeerConnection','RTCDataChannel','WebTransport'])try{Object.defineProperty(window,n,{value:undefined})}catch{}",injectionTime:.atDocumentStart,forMainFrameOnly:false,in:.page))
        set.upgradeKnownHostsToHTTPS = true
        return set
    }

    // MARK: Loading

    /// Loads an address and waits until there is something to read.
    func open(_ url:URL,seconds:Double = 25) async throws {
        if let no = permits(url) { throw AgentProblem(no) }
        fault = nil; document = nil
        let url = Self.secured(url)
        guard await NetGate.shared.open() else { throw AgentProblem("The browser could not start its connection. Try again.") }
        await Shield.shared.cover(view.configuration.userContentController,for:url,settings:settings())
        var request = URLRequest(url:url,timeoutInterval:seconds)
        request.setValue("1",forHTTPHeaderField:"DNT")
        view.load(request)
        try await settle(seconds)
    }
    /// The same address, asked for with encryption.
    static func secured(_ url:URL) -> URL {
        guard url.scheme?.lowercased() == "http", url.port == nil || url.port == 80, !GuardedLine.isHere(url.host() ?? ""), var parts = URLComponents(url:url,resolvingAgainstBaseURL:false) else { return url }
        parts.scheme = "https"; parts.port = nil
        return parts.url ?? url
    }
    /// Waits for loading to end and the page to stop changing. A page that never rests is used as it is.
    func settle(_ seconds:Double = 12,quiet:Double = 420) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        try await Task.sleep(for:.milliseconds(120))
        while ContinuousClock.now < end {
            try Task.checkCancellation()
            if let fault { throw AgentProblem(fault) }
            if document != nil { return }
            if !fetching.isEmpty { try await Task.sleep(for:.milliseconds(120)); continue }
            let now = try? await state()
            if let now, now["ready"] as? String != "loading", !view.isLoading || view.estimatedProgress > 0.85, (now["quiet"] as? Double ?? 0) > quiet { return }
            try await Task.sleep(for:.milliseconds(110))
        }
        if let fault { throw AgentProblem(fault) }
        guard view.url != nil, view.url?.scheme != "about" else { throw AgentProblem("The page did not answer in time.") }
    }

    // MARK: The page script

    func run(_ body:String,_ arguments:[String:Any] = [:]) async throws -> Any? {
        do { return try await view.callAsyncJavaScript("if(!window.vx)return null;" + body,arguments:arguments,contentWorld:Self.world) }
        catch let fault as WKError where [.webContentProcessTerminated,.webViewInvalidated].contains(fault.code) { throw AgentProblem("The page stopped working. Open it again.") }
        catch { throw AgentProblem("The page changed while it was used. Look at it again.") }
    }
    func state() async throws -> [String:Any] { try await run("return vx.state()") as? [String:Any] ?? [:] }
    func picture() async -> UIImage? {
        let set = WKSnapshotConfiguration()
        set.afterScreenUpdates = false
        return try? await view.takeSnapshot(configuration:set)
    }
    func close() {
        watch = []
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.removeFromSuperview()
        view.loadHTMLString("",baseURL:nil)
    }

    // MARK: Navigation

    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,preferences:WKWebpagePreferences) async -> (WKNavigationActionPolicy,WKWebpagePreferences) {
        guard let url = action.request.url else { return (.cancel,preferences) }
        let main = action.targetFrame?.isMainFrame ?? true
        // Mail, phone and store links would leave the app.
        guard ["http","https","about","blob","data"].contains(url.scheme?.lowercased() ?? "") else { if main { fault = "The page tried to open another app. That is not allowed." }; return (.cancel,preferences) }
        if main, let no = permits(url) { fault = no; return (.cancel,preferences) }
        if main {
            preferences.allowsContentJavaScript = runsScripts(url)
            if url.host() != self.url?.host() { await Shield.shared.cover(webView.configuration.userContentController,for:url,settings:settings()) }
        }
        return (action.shouldPerformDownload ? .download : .allow,preferences)
    }
    func webView(_ webView:WKWebView,decidePolicyFor response:WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame else { return .allow }
        let mime = response.response.mimeType ?? ""
        if mime == "application/pdf" { return .download }
        if let code = (response.response as? HTTPURLResponse)?.statusCode, code >= 400, code != 403, code != 429 || !response.canShowMIMEType { if code >= 500 || code == 404 || code == 410 { fault = "The site answered with error \(code)." } }
        return response.canShowMIMEType ? .allow : .download
    }
    func webView(_ webView:WKWebView,respondTo challenge:URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition,URLCredential?) {
        let answer = await GuardedLine.answer(challenge)
        // Something a page brings along just stays away. The page itself says why it did not open.
        if answer.0 == .cancelAuthenticationChallenge, let host = asked ?? url?.host(), Wall.plain(host) == Wall.plain(challenge.protectionSpace.host) { fault = Self.reason(host) }
        return answer
    }
    /// Why a site was refused, for the assistant to pass on.
    static func reason(_ host:String?) -> String? {
        let name = host ?? "This site"
        return switch Refusals.shared.reason(host) {
        case .wall: "\(name) is on Veloxity's list of sites and networks that are never opened. Use another source."
        case .plain: "\(name) does not encrypt its connection, so it was not opened. Use another source."
        case .certificate: "\(name) has a certificate that is not valid, so it was not opened. Use another source."
        case .authority(let who): "\(name) uses a certificate from a Chinese authority (\(who)). Veloxity does not open such sites. Use another source."
        case nil: nil
        }
    }
    /// The site of the load that is going on.
    private var asked:String?
    func webView(_ webView:WKWebView,didReceiveServerRedirectForProvisionalNavigation navigation:WKNavigation!) { asked = webView.url?.host() }
    func webView(_ webView:WKWebView,didStartProvisionalNavigation navigation:WKNavigation!) { fault = nil; document = nil; asked = webView.url?.host() }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) { failed(error) }
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error) { failed(error) }
    private func failed(_ error:Error) {
        let error = error as NSError
        // Cancelled by a newer load, or turned into a file.
        guard error.code != NSURLErrorCancelled, !(error.domain == "WebKitErrorDomain" && error.code == 102) else { return }
        fault = fault ?? Self.reason((error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.host() ?? asked) ?? (error.code == NSURLErrorNotConnectedToInternet ? "There is no connection." : "The page could not be opened: " + String(error.localizedDescription.prefix(160)))
    }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView) {
        // iOS takes memory back from pages. One quiet reload, then it is a fault.
        guard !crashed else { fault = "The page used too much memory."; return }
        crashed = true
        webView.reload()
    }

    // MARK: Windows and questions

    func webView(_ webView:WKWebView,createWebViewWith configuration:WKWebViewConfiguration,for action:WKNavigationAction,windowFeatures:WKWindowFeatures) -> WKWebView? { opened?(configuration,action.request) }
    func webView(_ webView:WKWebView,runJavaScriptAlertPanelWithMessage message:String,initiatedByFrame frame:WKFrameInfo) async {}
    func webView(_ webView:WKWebView,runJavaScriptConfirmPanelWithMessage message:String,initiatedByFrame frame:WKFrameInfo) async -> Bool { await asks?(String(message.prefix(300))) ?? false }
    func webView(_ webView:WKWebView,runJavaScriptTextInputPanelWithPrompt prompt:String,defaultText:String?,initiatedByFrame frame:WKFrameInfo) async -> String? { nil }
    func webView(_ webView:WKWebView,decideMediaCapturePermissionsFor origin:WKSecurityOrigin,initiatedBy frame:WKFrameInfo,type:WKMediaCaptureType) async -> WKPermissionDecision { .deny }

    // MARK: Files

    func webView(_ webView:WKWebView,navigationAction:WKNavigationAction,didBecome download:WKDownload) { download.delegate = self }
    func webView(_ webView:WKWebView,navigationResponse:WKNavigationResponse,didBecome download:WKDownload) { download.delegate = self }
    /// Set when a file is wanted, so that a page cannot start one by itself.
    var wantsFile = false
    static let largest:Int64 = 200 << 20

    func download(_ download:WKDownload,decideDestinationUsing response:URLResponse,suggestedFilename name:String) async -> URL? {
        let safe = name.components(separatedBy:CharacterSet(charactersIn:"/\\:")).last.flatMap { $0.isEmpty || $0.hasPrefix(".") ? nil : String($0.suffix(120)) } ?? "file"
        guard response.expectedContentLength < Self.largest else { fault = "The file is too large."; return nil }
        if wantsFile {
            guard let folder = await keeps?(safe,response.url,response.expectedContentLength) else { fault = "The person did not want the file."; return nil }
            var target = folder.appending(path:safe), copy = 2
            while FileManager.default.fileExists(atPath:target.path) { target = folder.appending(path:(safe as NSString).deletingPathExtension + " \(copy)" + (safe.contains(".") ? "." + (safe as NSString).pathExtension : "")); copy += 1 }
            fetching[ObjectIdentifier(download)] = (target,false)
            return target
        }
        // A document is read and thrown away. Anything else stays where it is.
        guard response.mimeType == "application/pdf", response.expectedContentLength < 40 << 20 else { fault = "This address is a file (\(safe)), not a page. Use browser_download if the person wants it."; return nil }
        let target = URL.temporaryDirectory.appending(path:UUID().uuidString + ".pdf")
        fetching[ObjectIdentifier(download)] = (target,true)
        url = response.url
        return target
    }
    func downloadDidFinish(_ download:WKDownload) {
        guard let (target,temporary) = fetching.removeValue(forKey:ObjectIdentifier(download)) else { return }
        guard temporary else { saved?(target); return }
        let from = download.originalRequest?.url ?? url ?? target
        Task.detached(priority:.userInitiated) {
            defer { try? FileManager.default.removeItem(at:target) }
            let read = PDFDocument(url:target).flatMap { file -> ([String],String)? in
                guard !file.isLocked else { return nil }
                let pages = (0..<min(file.pageCount,120)).map { file.page(at:$0)?.string ?? "" }
                return (pages,file.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? "")
            }
            await MainActor.run {
                guard let read, !read.0.joined().trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { self.fault = "The document has no text that can be read."; return }
                let title = read.1.isEmpty ? from.lastPathComponent : read.1
                self.document = (from,read.0,title)
                self.title = title
            }
        }
    }
    func download(_ download:WKDownload,didFailWithError error:Error,resumeData:Data?) {
        if let (target,_) = fetching.removeValue(forKey:ObjectIdentifier(download)) { try? FileManager.default.removeItem(at:target) }
        fault = fault ?? "The file could not be fetched."
    }
}

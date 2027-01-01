import SwiftUI
import UIKit
import WebKit

/// Opens a link that is touched in a label. Everything else in the label stays as it was.
final class LinkTap:UITapGestureRecognizer,UIGestureRecognizerDelegate {
    private weak var label:UILabel?
    private var link:URL?
    init(_ label:UILabel) {
        self.label = label
        super.init(target:nil,action:nil)
        addTarget(self,action:#selector(tapped))
        delegate = self
    }
    func gestureRecognizer(_ gesture:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool {
        link = label.flatMap { find(touch.location(in:$0),$0) }
        return link != nil
    }
    @objc private func tapped() {
        guard let link else { return }
        var next:UIResponder? = label
        while let now = next { if let desk = now as? NativeWorkspace { desk.open(link); return }; next = now.next }
        if link.scheme != CitationInk.scheme { UIApplication.shared.open(link) }
    }
    private func find(_ point:CGPoint,_ label:UILabel) -> URL? {
        guard let text = label.attributedText, text.length > 0 else { return nil }
        let store = NSTextStorage(attributedString:text), manager = NSLayoutManager(), box = NSTextContainer(size:CGSize(width:label.bounds.width,height:.greatestFiniteMagnitude))
        box.lineFragmentPadding = 0
        manager.addTextContainer(box); store.addLayoutManager(manager)
        manager.ensureLayout(for:box)
        var best:(URL,CGFloat)?
        text.enumerateAttribute(.link,in:NSRange(location:0,length:text.length)) { value,range,_ in
            guard let url = value as? URL ?? (value as? String).flatMap(URL.init(string:)) else { return }
            manager.enumerateEnclosingRects(forGlyphRange:manager.glyphRange(forCharacterRange:range,actualCharacterRange:nil),withinSelectedGlyphRange:NSRange(location:NSNotFound,length:0),in:box) { rect,_ in
                // A number is small, a fingertip is not.
                let near = rect.insetBy(dx:-14,dy:-9)
                guard near.contains(point) else { return }
                let far = hypot(rect.midX - point.x,rect.midY - point.y)
                if best == nil || far < best!.1 { best = (url,far) }
            }
        }
        return best?.0
    }
}

/// Draws the numbers of sources small and raised. Numbers side by side become one.
@MainActor enum CitationInk {
    static let scheme = "veloxity-source"
    static func draw(_ text:NSAttributedString,_ sources:[TurnSource],_ turn:UUID) -> NSAttributedString {
        let known = Dictionary(sources.map { ($0.id,$0) }) { a,_ in a }
        let out = NSMutableAttributedString(attributedString:text)
        guard let find = try? NSRegularExpression(pattern:"\\s?(?:\\[\\d{1,2}\\])+") else { return text }
        for match in find.matches(in:text.string,range:NSRange(location:0,length:text.length)).reversed() {
            let base = text.attribute(.font,at:match.range.location,effectiveRange:nil) as? UIFont ?? .reply()
            // Code keeps its brackets.
            guard !base.fontDescriptor.symbolicTraits.contains(.traitMonoSpace), text.attribute(.link,at:match.range.location + match.range.length - 1,effectiveRange:nil) == nil else { continue }
            let ids = (text.string as NSString).substring(with:match.range).split(whereSeparator:{ !$0.isNumber }).compactMap { Int($0) }.filter { known[$0] != nil }
            guard !ids.isEmpty, let link = URL(string:"\(scheme)://\(turn.uuidString)/" + ids.map(String.init).joined(separator:",")) else { out.replaceCharacters(in:match.range,with:""); continue }
            let books = ids.allSatisfy { known[$0]?.kind == .library }
            out.replaceCharacters(in:match.range,with:NSAttributedString(string:"\u{2009}" + ids.map { L10n.number($0) }.joined(separator:"\u{2009},\u{2009}") + "\u{2009}",attributes:[
                .font:UIFont.face(ofSize:base.pointSize * 0.7,weight:.semibold),.baselineOffset:base.pointSize * 0.32,.link:link,
                .foregroundColor:books ? TideTheme.reply.color : TideTheme.controlAccent.color,.underlineStyle:0]))
        }
        return out
    }
}

/// How many things were read, and of which kind.
final class SourceRow:PressFeedbackButton {
    init(_ sources:[TurnSource],open:@escaping ()->Void) {
        super.init(frame:.zero)
        let row = UIStackView()
        row.spacing = 7
        row.alignment = .center
        row.isUserInteractionEnabled = false
        let web = sources.contains { $0.kind == .web }, books = sources.contains { $0.kind == .library }
        for name in [books ? "book" : nil,web ? "globe" : nil].compactMap({ $0 }) {
            let mark = UIImageView(image:glyph(name,withConfiguration:UIImage.SymbolConfiguration(pointSize:15,weight:.regular)))
            mark.tintColor = TideTheme.reply.color
            mark.contentMode = .scaleAspectFit
            mark.widthAnchor.constraint(equalToConstant:17).isActive = true
            mark.heightAnchor.constraint(equalToConstant:17).isActive = true
            row.addArrangedSubview(mark)
        }
        let label = UILabel()
        label.text = sources.count == 1 ? sources[0].title : BrowserAgent.say("%lld sources",sources.count)
        label.font = .face(forTextStyle:.subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = TideTheme.reply.color
        label.lineBreakMode = .byTruncatingTail
        row.addArrangedSubview(label)
        backgroundColor = TideTheme.button.color
        layer.cornerCurve = .continuous
        layer.cornerRadius = 18
        install(row)
        NSLayoutConstraint.activate([heightAnchor.constraint(greaterThanOrEqualToConstant:36),row.centerYAnchor.constraint(equalTo:centerYAnchor),row.topAnchor.constraint(greaterThanOrEqualTo:topAnchor,constant:7),
                                     row.leadingAnchor.constraint(equalTo:leadingAnchor,constant:13),row.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-15)])
        accessibilityLabel = BrowserAgent.say("Sources") + ", " + (label.text ?? "")
        accessibilityIdentifier = "source-row"
        addAction(UIAction { _ in open() },for:.touchUpInside)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func point(inside point:CGPoint,with event:UIEvent?) -> Bool { bounds.insetBy(dx:-4,dy:-5).contains(point) }
}

@MainActor enum SourceDesk {
    static func show(_ sources:[TurnSource],cited:[Int],from page:UIViewController) {
        var sheet:UIViewController?
        sheet = SheetKit.host(SourceList(sources:sources,cited:Set(cited),open:{ source in if let sheet { open(source,from:sheet) } },close:{ sheet?.dismiss(animated:true); sheet = nil }),tall:false)
        page.present(sheet!,animated:true)
    }
    static func open(_ source:TurnSource,from page:UIViewController) {
        var sheet:UIViewController?
        sheet = SheetKit.host(SourceReader(source:source,close:{ sheet?.dismiss(animated:true); sheet = nil }))
        page.present(sheet!,animated:true)
    }
}

struct SourceList:View {
    let sources:[TurnSource], cited:Set<Int>, open:(TurnSource)->Void, close:()->Void
    var body:some View {
        SheetPage(title:BrowserAgent.say("Sources"),close:close) {
            group(BrowserAgent.say("From your libraries"),sources.filter { $0.kind == .library })
            group(BrowserAgent.say("From the web"),sources.filter { $0.kind == .web })
        }
    }
    @ViewBuilder private func group(_ title:String,_ list:[TurnSource]) -> some View {
        if !list.isEmpty {
            Plate(title:title) {
                ForEach(list.sorted { cited.contains($0.id) && !cited.contains($1.id) }) { source in
                    if source.id != list.sorted(by:{ cited.contains($0.id) && !cited.contains($1.id) }).first?.id { PlateLine(inset:54) }
                    Button { open(source) } label:{ row(source) }.buttonStyle(PlatePress())
                }
            }
        }
    }
    /// The passage as a person would quote it: without notes about pictures and without list marks.
    static func words(_ passage:String) -> String? {
        let text = passage.replacingOccurrences(of:#"\(Picture: [^)]*\)"#,with:" ",options:.regularExpression)
            .replacingOccurrences(of:#"(?m)^\s*(?:[-*•#>]+|\d+[.)])\s+"#,with:"",options:.regularExpression)
            .replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression).trimmingCharacters(in:.whitespaces)
        return text.isEmpty ? nil : text
    }
    private func row(_ source:TurnSource) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:14) {
            Text(L10n.number(source.id)).font(.face(.subheadline)).monospacedDigit().foregroundStyle(cited.contains(source.id) ? SheetKit.tint : SheetKit.soft).frame(width:24)
            VStack(alignment:.leading,spacing:4) {
                Text(source.title).font(.face(.body)).foregroundStyle(SheetKit.ink)
                Text(SourceReader.origin(source)).font(.face(.footnote)).foregroundStyle(SheetKit.soft)
                if let words = Self.words(source.passage) { Text(words).font(Font(TideTheme.serif(15,.regular,.subheadline))).foregroundStyle(SheetKit.ink.opacity(0.78)).lineLimit(3).padding(.top,2) }
                if !cited.contains(source.id) { Text(BrowserAgent.say("Read, but not used in the answer")).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }
            }
            .multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading)
        }
        .padding(16).contentShape(Rectangle())
    }
}

/// The page or the article itself, at the passage that was used.
struct SourceReader:View {
    let source:TurnSource, close:()->Void
    @State private var found:Bool?
    @State private var fault = ""
    static func origin(_ source:TurnSource) -> String {
        switch source.kind {
        case .library: [source.origin,source.language,source.edition.isEmpty ? "" : BrowserAgent.say("edition of %@",source.edition)].filter { !$0.isEmpty }.joined(separator:", ")
        case .web:
            [source.origin,source.primary ? BrowserAgent.say("original source") : "",source.published.isEmpty ? "" : BrowserAgent.say("published %@",day(source.published)),BrowserAgent.say("read %@",L10n.date(source.read))].filter { !$0.isEmpty }.joined(separator:", ")
        }
    }
    private static func day(_ text:String) -> String {
        let read = DateFormatter()
        read.locale = Locale(identifier:"en_US_POSIX"); read.dateFormat = "yyyy-MM-dd"
        return read.date(from:String(text.prefix(10))).map { L10n.date($0,timeStyle:.omitted) } ?? text
    }
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                RoundGlass("xmark",label:L10n.string("Close",table:.common),action:close)
                VStack(spacing:2) {
                    Text(source.title).font(.face(.headline)).lineLimit(1)
                    Text(source.kind == .web ? source.origin : Self.origin(source)).font(.face(.footnote)).foregroundStyle(SheetKit.soft).lineLimit(1)
                }
                .frame(maxWidth:.infinity).accessibilityElement(children:.combine)
                if source.kind == .web, let url = URL(string:source.place) { RoundGlass("globe",label:BrowserAgent.say("Open in Safari")) { UIApplication.shared.open(url) } } else { Color.clear.frame(width:44,height:44) }
            }
            .padding(.horizontal,18).padding(.top,18).padding(.bottom,10)
            ZStack(alignment:.bottom) {
                SourceWeb(source:source,found:$found,fault:$fault).ignoresSafeArea(edges:.bottom)
                if !fault.isEmpty { Text(fault).font(.face(.body)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.center).padding(32).frame(maxWidth:.infinity,maxHeight:.infinity).background(SheetKit.paper) }
                if found == false, fault.isEmpty { Text(BrowserAgent.say("The page has changed since it was read. The passage was not found.")).font(.face(.subheadline)).padding(.horizontal,18).padding(.vertical,12).modifier(GlassShape(shape:Capsule())).padding(.horizontal,20).padding(.bottom,24) }
            }
        }
        .background(SheetKit.paper).foregroundStyle(SheetKit.ink).tint(SheetKit.tint)
    }
}
private struct SourceWeb:UIViewRepresentable {
    let source:TurnSource
    @Binding var found:Bool?
    @Binding var fault:String
    func makeCoordinator() -> Hand { Hand(self) }
    func makeUIView(context:Context) -> WKWebView {
        let store = WKWebsiteDataStore.nonPersistent(), settings = BrowserSettings.load()
        // A library page stays on the device, so nothing may leave through it.
        store.proxyConfigurations = NetGate.shared.proxies(for:"source",tor:settings.throughTor)
        let set = BrowserPage.configuration(store,tor:settings.throughTor)
        set.setURLSchemeHandler(ZIMPages(),forURLScheme:ZIMPages.scheme)
        let view = WKWebView(frame:.zero,configuration:set)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        view.isOpaque = false
        view.backgroundColor = TideTheme.paper.color
        let url = source.kind == .web ? URL(string:source.place) : source.library.flatMap(UUID.init(uuidString:)).flatMap { ZIMPages.url($0,source.place) }
        if source.kind == .library, source.library.flatMap(UUID.init(uuidString:)).flatMap(KnowledgeShelf.shared.library) == nil { DispatchQueue.main.async { fault = BrowserAgent.say("This library was removed from the device.") } }
        else if let url, source.kind == .web {
            if Wall.shared.refuses(url) { DispatchQueue.main.async { fault = SourceWeb.reason(url.host()) ?? "" } }
            else {
                Task { @MainActor in
                    if settings.throughTor { try? await TorLink.shared.connect() }
                    guard await NetGate.shared.open() else { fault = URLError(.cannotConnectToHost).localizedDescription; return }
                    store.proxyConfigurations = NetGate.shared.proxies(for:"source",tor:settings.throughTor)
                    await Shield.shared.cover(set.userContentController,for:url,settings:settings)
                    view.load(URLRequest(url:BrowserPage.secured(url)))
                }
            }
        }
        else if let url { view.load(URLRequest(url:url)) }
        return view
    }
    func updateUIView(_ view:WKWebView,context:Context) {}
    /// Why a page was refused, in the person's language.
    static func reason(_ host:String?) -> String? {
        switch Refusals.shared.reason(host) {
        case .wall: BrowserAgent.say("This site is on the list of sites that are never opened.")
        case .plain: BrowserAgent.say("This site does not encrypt its connection, so it was not opened.")
        case .certificate: BrowserAgent.say("This site’s certificate is not valid, so it was not opened.")
        case .authority: BrowserAgent.say("This site uses a certificate from a Chinese authority, so it was not opened.")
        case nil: nil
        }
    }
    final class Hand:NSObject,WKNavigationDelegate {
        let page:SourceWeb
        private var marked = false
        init(_ page:SourceWeb) { self.page = page }
        func webView(_ web:WKWebView,didFinish navigation:WKNavigation!) {
            guard !marked, !page.source.passage.isEmpty else { return }
            marked = true
            Task { @MainActor in
                // Late text gets a second chance.
                for wait in [0,900,2200] {
                    try? await Task.sleep(for:.milliseconds(wait))
                    if (try? await web.callAsyncJavaScript("return window.vx?vx.mark(passage):false",arguments:["passage":page.source.passage],contentWorld:BrowserPage.world)) as? Bool == true { page.found = true; return }
                }
                page.found = false
            }
        }
        func webView(_ web:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) { 
            let error = error as NSError
            let why = SourceWeb.reason((error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.host() ?? web.url?.host())
            if let why { page.fault = why } else if error.code != NSURLErrorCancelled { page.fault = error.localizedDescription }
        }
        func webView(_ web:WKWebView,respondTo challenge:URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition,URLCredential?) { await GuardedLine.answer(challenge) }
        func webView(_ web:WKWebView,decidePolicyFor action:WKNavigationAction,preferences:WKWebpagePreferences) async -> (WKNavigationActionPolicy,WKWebpagePreferences) {
            let scheme = action.request.url?.scheme ?? ""
            if page.source.kind == .library { preferences.allowsContentJavaScript = false }
            if page.source.kind == .library, scheme != ZIMPages.scheme {
                // A link out of the library leaves the device, so it opens where people browse.
                if action.navigationType == .linkActivated, let url = action.request.url, ["http","https"].contains(scheme) { await UIApplication.shared.open(url) }
                return (.cancel,preferences)
            }
            return (["http","https","about","data","blob",ZIMPages.scheme].contains(scheme) ? .allow : .cancel,preferences)
        }
    }
}

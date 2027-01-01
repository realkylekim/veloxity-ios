import UIKit
import AuthenticationServices
import CryptoKit
import SafariServices

struct WebLogin {
    enum Method:String, CaseIterable {
        case google, microsoft, apple, email
        var title:String {
            switch self {
            case .google: return "Continue with Google"
            case .microsoft: return "Continue with Microsoft"
            case .apple: return "Sign in with Apple"
            case .email: return "Continue with email"
            }
        }
    }
    static let scheme = "si.veloxity.chat.auth"
    private static var endpoint:URL { Service.dash.appendingPathComponent("api/ios-auth") }
    private static func encoded(_ data:Data) -> String {
        data.base64EncodedString().replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"=",with:"")
    }
    private static func nonce() -> String {
        SymmetricKey(size:.bits256).withUnsafeBytes { encoded(Data($0)) }
    }
    let state = nonce(), verifier = nonce()
    let method:Method
    init(_ method:Method) { self.method = method }
    var start:URL {
        let proof = Self.encoded(Data(SHA256.hash(data:Data(verifier.utf8))))
        return Self.endpoint.appending(queryItems:[.init(name:"provider",value:method.rawValue),.init(name:"challenge",value:proof),.init(name:"state",value:state)])
    }
    func exchange(_ callback:URL) -> URLRequest? {
        guard let url = URLComponents(url:callback,resolvingAgainstBaseURL:false),
              url.scheme == Self.scheme, url.host == "signin", url.path.isEmpty,
              url.fragment == nil, url.user == nil, url.password == nil, url.port == nil,
              let query = url.queryItems, query.count == 2,
              query.first(where:{$0.name == "state"})?.value == state,
              let code = query.first(where:{$0.name == "code"})?.value,
              code.utf8.count == 43, code.range(of:"^[A-Za-z0-9_-]+$",options:.regularExpression) != nil else { return nil }
        var req = URLRequest(url:Self.endpoint, cachePolicy:.reloadIgnoringLocalCacheData, timeoutInterval:20)
        req.httpMethod = "POST"
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.httpBody = try? JSONEncoder().encode(["verifier":verifier,"code":code,"state":state])
        return req
    }
}

private final class ProviderButton:PressFeedbackButton {
    let caption = UILabel()
    init(_ method:WebLogin.Method) {
        super.init(frame:.zero)
        configuration = .tideGlass()
        accessibilityLabel = L10n.string(method.title, table: .common)
        accessibilityIdentifier = "signin-" + method.rawValue
        let mark = UIImageView(image:Self.icon(method))
        mark.contentMode = .scaleAspectFit
        mark.accessibilityIdentifier = "mark-" + method.rawValue
        caption.font = UIFontMetrics(forTextStyle:.body).scaledFont(for:.face(ofSize:17,weight:.medium))
        caption.adjustsFontForContentSizeCategory = true
        caption.textColor = .white
        caption.text = L10n.string(method.title, table: .common)
        caption.numberOfLines = 0
        let line = UIStackView(arrangedSubviews:[mark,caption])
        line.spacing = 13; line.alignment = .center; line.isUserInteractionEnabled = false
        install(line)
        NSLayoutConstraint.activate([
            mark.widthAnchor.constraint(equalToConstant:22),mark.heightAnchor.constraint(equalToConstant:22),
            heightAnchor.constraint(greaterThanOrEqualToConstant:52),
            line.centerXAnchor.constraint(equalTo:centerXAnchor),line.centerYAnchor.constraint(equalTo:centerYAnchor),
            line.topAnchor.constraint(greaterThanOrEqualTo:topAnchor,constant:12),
            line.leadingAnchor.constraint(greaterThanOrEqualTo:leadingAnchor,constant:18)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }

    private static func icon(_ method:WebLogin.Method) -> UIImage? {
        if method == .apple {
            return UIImage(systemName:"apple.logo",withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.medium))?.withTintColor(.white,renderingMode:.alwaysOriginal)
        }
        return UIGraphicsImageRenderer(size:CGSize(width:24,height:24)).image { renderer in
            let c = renderer.cgContext
            func color(_ rgb:Int) -> UIColor {
                UIColor(red:CGFloat(rgb>>16)/255,green:CGFloat((rgb>>8)&255)/255,blue:CGFloat(rgb&255)/255,alpha:1)
            }
            switch method {
            case .email:
                // Rounded blue enamel envelope with a folded white flap.
                let box = UIBezierPath(roundedRect:CGRect(x:0.5,y:3,width:23,height:18),cornerRadius:4.5)
                box.addClip()
                let stops = [color(0x73E5FF).cgColor,color(0x4279FF).cgColor]
                if let gradient = CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:stops as CFArray,locations:nil) {
                    c.drawLinearGradient(gradient,start:CGPoint(x:12,y:3),end:CGPoint(x:12,y:21),options:[])
                }
                let flap = UIBezierPath()
                flap.move(to:CGPoint(x:1.6,y:5.6))
                flap.addLine(to:CGPoint(x:10,y:12))
                flap.addQuadCurve(to:CGPoint(x:14,y:12),controlPoint:CGPoint(x:12,y:13.5))
                flap.addLine(to:CGPoint(x:22.4,y:5.6))
                flap.lineCapStyle = .round; flap.lineWidth = 1.85
                UIColor.white.setStroke(); flap.stroke()
            case .microsoft:
                for (i,value) in [0xF35325,0x81BC06,0x05A6F0,0xFFBA08].enumerated() {
                    color(value).setFill()
                    c.fill(CGRect(x:1.5+CGFloat(i%2)*11.2,y:1.5+CGFloat(i/2)*11.2,width:9.8,height:9.8))
                }
            case .google:
                let blue = color(0x4285F4)
                for (start,end,tint) in [(0.0,0.84,blue),(0.84,2.68,color(0x34A853)),(2.68,3.61,color(0xFBBC05)),(3.61,5.48,color(0xEA4335))] {
                    let arc = UIBezierPath(arcCenter:CGPoint(x:12,y:12),radius:8.95,startAngle:start,endAngle:end+0.015,clockwise:true)
                    tint.setStroke(); arc.lineWidth = 4.25; arc.stroke()
                }
                blue.setFill(); c.fill(CGRect(x:12,y:10,width:11.06,height:4.05))
            case .apple: break
            }
        }.withRenderingMode(.alwaysOriginal)
    }
}

final class SignInController:UIViewController, ASWebAuthenticationPresentationContextProviding, UITextViewDelegate {
    var finished:((Bool)->Void)?
    private var session:ASWebAuthenticationSession?
    private var buttons:[UIButton] = []
    private let message = UILabel()
    private var exchanging = false
    private var stacked:[NSLayoutConstraint] = []
    private var split:[NSLayoutConstraint] = []
    private var useSplit = false
    private var safeBottom:NSLayoutConstraint!
    private var leadingMargin:NSLayoutConstraint!
    private var trailingMargin:NSLayoutConstraint!
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let wide = view.safeAreaLayoutGuide.layoutFrame.width >= 760 && view.bounds.width > view.bounds.height &&
            !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        leadingMargin.constant = view.safeAreaInsets.left
        trailingMargin.constant = -view.safeAreaInsets.right
        safeBottom.constant = -max(22,view.safeAreaInsets.bottom+6)
        if wide != useSplit {
            NSLayoutConstraint.deactivate(useSplit ? split:stacked)
            useSplit = wide
            NSLayoutConstraint.activate(wide ? split:stacked)
        }
    }
    private let close = PressFeedbackButton(type:.custom)
    override var preferredStatusBarStyle:UIStatusBarStyle { .lightContent }
    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        let sky = ParticleSky()
        view.install(sky); sky.pinEdges(to:view)
        let scroll = UIScrollView()
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false
        view.install(scroll); scroll.pinEdges(to:view)
        let canvas = UIView()
        scroll.install(canvas)
        let column = UIView()
        canvas.install(column)
        let brand = UILabel()
        brand.attributedText = NSAttributedString(string:"Veloxity",attributes:[.font:UIFont.face(ofSize:59,weight:.medium),.kern:-2.8])
        brand.textColor = .white; brand.accessibilityTraits = .header
        brand.textAlignment = .center; brand.adjustsFontSizeToFitWidth = true; brand.minimumScaleFactor = 0.6
        let tagline = UILabel()
        tagline.font = UIFontMetrics(forTextStyle:.footnote).scaledFont(for:.code(ofSize:14,weight:.regular))
        tagline.adjustsFontForContentSizeCategory = true
        tagline.text = L10n.string("Think beyond the ordinary.", table: .common)
        tagline.textColor = .white.withAlphaComponent(0.94)
        tagline.textAlignment = .center; tagline.numberOfLines = 0
        let title = UIStackView(arrangedSubviews:[brand,tagline])
        title.axis = .vertical; title.spacing = 2
        title.layer.shadowColor = UIColor.black.cgColor; title.layer.shadowOpacity = 0.7; title.layer.shadowRadius = 10
        title.layer.shadowOffset = .zero
        column.install(title)
        let list = UIStackView()
        list.axis = .vertical; list.spacing = 11
        column.install(list)
        for method in WebLogin.Method.allCases {
            let button = ProviderButton(method)
            list.addArrangedSubview(button)
            if let first = buttons.first as? ProviderButton {
                button.caption.widthAnchor.constraint(equalTo:first.caption.widthAnchor).isActive = true
            }
            button.addAction(UIAction { [weak self] _ in self?.begin(method) },for:.touchUpInside)
            buttons.append(button)
        }
        message.textColor = .white; message.textAlignment = .center
        message.font = .face(forTextStyle:.footnote); message.numberOfLines = 0; message.isHidden = true
        list.addArrangedSubview(message)
        let legal = UITextView()
        legal.backgroundColor = .clear
        legal.isScrollEnabled = false
        legal.isEditable = false
        legal.textContainer.lineFragmentPadding = 0
        legal.textContainerInset = .init(top:10,left:0,bottom:10,right:0)
        legal.delegate = self
        legal.adjustsFontForContentSizeCategory = true
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attributes:[NSAttributedString.Key:Any] = [
            .font:UIFont.face(forTextStyle:.caption2),
            .foregroundColor:UIColor(white:0.78,alpha:1), .paragraphStyle:style
        ]
        let line = NSMutableAttributedString(string:L10n.string("By continuing, you agree to our", table: .common)+" ",attributes:attributes)
        for (title,path) in [("Terms","terms"),("Privacy","privacy")] {
            if path == "privacy" { line.append(NSAttributedString(string:L10n.string(" & ", table: .common),attributes:attributes)) }
            var link = attributes
            link[.link] = URL(string:"https://veloxity.si/legal/"+path)
            line.append(NSAttributedString(string:L10n.string(title, table: .common),attributes:link))
        }
        legal.linkTextAttributes = [.foregroundColor:UIColor.white,.underlineStyle:NSUnderlineStyle.single.rawValue]
        legal.attributedText = line
        list.setCustomSpacing(4,after:message)
        list.addArrangedSubview(legal)
        let offline = UIButton(type:.system)
        offline.setTitle(L10n.string(ModelHub.entry, table: .common),for:.normal)
        offline.setTitleColor(.white,for:.normal)
        offline.titleLabel?.font = .face(forTextStyle:.footnote)
        offline.titleLabel?.adjustsFontForContentSizeCategory = true
        offline.titleLabel?.numberOfLines = 1
        offline.titleLabel?.adjustsFontSizeToFitWidth = true
        offline.titleLabel?.minimumScaleFactor = 0.68
        offline.accessibilityTraits = .link
        offline.addAction(UIAction { [weak self] _ in
            guard let self, !exchanging else { return }
            ModelHub.show(self) { [weak self] in self?.finish(true) }
        },for:.touchUpInside)
        offline.accessibilityIdentifier = "signin.local"
        offline.heightAnchor.constraint(greaterThanOrEqualToConstant:48).isActive = true
        list.addArrangedSubview(offline)
        var closeStyle = UIButton.Configuration.tideGlass()
        closeStyle.image = UIImage(icon:"xmark",withConfiguration:UIImage.SymbolConfiguration(pointSize:15,weight:.semibold))
        closeStyle.baseForegroundColor = .white
        close.configuration = closeStyle
        close.accessibilityLabel = L10n.string("accessibility.navigation_drawer.close", table: .accessibility); close.accessibilityIdentifier = "dismissSignIn"
        close.addAction(UIAction { [weak self] _ in self?.finish(false) },for:.touchUpInside)
        view.install(close)
        let safe = view.safeAreaLayoutGuide, content = scroll.contentLayoutGuide
        let compact = column.heightAnchor.constraint(equalTo:scroll.frameLayoutGuide.heightAnchor)
        compact.priority = .init(720)
        let anchor = NSLayoutConstraint(item:brand,attribute:.centerY,relatedBy:.equal,toItem:column,attribute:.bottom,multiplier:0.31,constant:0)
        anchor.priority = .defaultLow
        let width = list.widthAnchor.constraint(equalTo:column.widthAnchor,constant:-44); width.priority = .defaultHigh
        safeBottom = list.bottomAnchor.constraint(equalTo:column.bottomAnchor,constant:-34)
        let splitWidth = list.widthAnchor.constraint(equalTo:column.widthAnchor,multiplier:0.42)
        splitWidth.priority = .init(999)
        let splitCenter = list.centerYAnchor.constraint(equalTo:column.centerYAnchor)
        splitCenter.priority = .defaultHigh
        stacked = [
            title.leadingAnchor.constraint(equalTo:list.leadingAnchor), title.trailingAnchor.constraint(equalTo:list.trailingAnchor),
            title.topAnchor.constraint(greaterThanOrEqualTo:column.topAnchor,constant:100),anchor,
            list.topAnchor.constraint(greaterThanOrEqualTo:title.bottomAnchor,constant:36),
            list.centerXAnchor.constraint(equalTo:column.centerXAnchor),width,safeBottom
        ]
        split = [
            splitWidth,splitCenter,
            list.topAnchor.constraint(greaterThanOrEqualTo:column.topAnchor,constant:80),
            list.bottomAnchor.constraint(lessThanOrEqualTo:column.bottomAnchor,constant:-42),
            NSLayoutConstraint(item:list,attribute:.centerX,relatedBy:.equal,toItem:column,attribute:.trailing,multiplier:0.72,constant:0),
            title.centerYAnchor.constraint(equalTo:list.centerYAnchor),
            title.widthAnchor.constraint(equalTo:column.widthAnchor,multiplier:0.38),
            NSLayoutConstraint(item:title,attribute:.centerX,relatedBy:.equal,toItem:column,attribute:.trailing,multiplier:0.265,constant:0)
        ]
        leadingMargin = column.leadingAnchor.constraint(equalTo:canvas.leadingAnchor)
        trailingMargin = column.trailingAnchor.constraint(equalTo:canvas.trailingAnchor)
        NSLayoutConstraint.activate(stacked + [
            canvas.topAnchor.constraint(equalTo:content.topAnchor),canvas.bottomAnchor.constraint(equalTo:content.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo:content.leadingAnchor),canvas.trailingAnchor.constraint(equalTo:content.trailingAnchor),
            canvas.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor),
            leadingMargin,trailingMargin,
            column.topAnchor.constraint(equalTo:canvas.topAnchor),column.bottomAnchor.constraint(equalTo:canvas.bottomAnchor),

            column.heightAnchor.constraint(greaterThanOrEqualTo:scroll.frameLayoutGuide.heightAnchor),compact,
            list.widthAnchor.constraint(lessThanOrEqualToConstant:440),
            traitCollection.userInterfaceIdiom == .pad ? close.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-15) : close.leadingAnchor.constraint(equalTo:safe.leadingAnchor,constant:15),
            close.topAnchor.constraint(equalTo:safe.topAnchor,constant:6),
            close.widthAnchor.constraint(equalToConstant:44),close.heightAnchor.constraint(equalToConstant:44)
        ])
    }
    func presentationAnchor(for session:ASWebAuthenticationSession) -> ASPresentationAnchor { view.window! }
    override func accessibilityPerformEscape() -> Bool { finish(false); return true }
    private func finish(_ success:Bool) {
        guard !exchanging else { return }
        session?.cancel(); session = nil
        let callback = finished
        finished = nil
        dismiss(animated:true) { callback?(success) }
    }
    private func fail() {
        message.isHidden = false; message.text = L10n.string("Couldn’t sign in. Please try again.", table: .common)
        UIAccessibility.post(notification:.announcement,argument:message.text)
    }
    func textView(_ textView:UITextView, primaryActionFor item:UITextItem, defaultAction:UIAction) -> UIAction? {
        guard case let .link(url) = item.content else { return defaultAction }
        return UIAction { [weak self] _ in self?.present(SFSafariViewController(url:url),animated:true) }
    }

    private func begin(_ method:WebLogin.Method) {
        guard session == nil, !exchanging, view.window != nil else { return }
        TouchFeedback.shared.play(.confirm)
        message.isHidden = true
        let login = WebLogin(method)
        let sheet = ASWebAuthenticationSession(url:login.start,callbackURLScheme:WebLogin.scheme) { [weak self] url,error in
            Task { @MainActor in
                guard let self else { return }
                self.session = nil
                if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { return }
                guard let url, let req = login.exchange(url) else { self.fail(); return }
                self.busy(true)
                do {
                    let (_,response) = try await URLSession.guarded.data(for:req)
                    guard let http = response as? HTTPURLResponse, http.statusCode == 204, http.url == req.url,
                          let expected = http.value(forHTTPHeaderField:"X-Veloxity-Account"), !expected.isEmpty else {
                        throw URLError(.userAuthenticationRequired)
                    }
                    // The session cookie changed, even if identity verification fails.
                    await Task.detached { PrefixCache.purge() }.value
                    await LocalEngine.shared.forget(scope:nil)
                    let user = try await ChatAPI().json("auth/me")
                    self.busy(false)
                    if Service.accountID(user) == expected { VeloxityShortcuts.refresh(); self.finish(true) } else { self.fail() }
                } catch { self.busy(false); self.fail() }
            }
        }
        sheet.presentationContextProvider = self
        sheet.prefersEphemeralWebBrowserSession = true
        session = sheet
        if !sheet.start() { session = nil; fail() }
    }
    private func busy(_ value:Bool) {
        exchanging = value; close.isEnabled = !value
        buttons.forEach { $0.isEnabled = !value }
        message.text = L10n.string("Signing in…", table: .common); message.isHidden = !value
    }
}

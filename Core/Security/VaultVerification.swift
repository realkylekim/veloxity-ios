import UIKit
import WebKit
import CryptoKit

/// Only the provider's human-verification widget runs in WebKit.
final class VaultVerification:UIViewController,WKScriptMessageHandler {
    let api:ChatAPI, needsMath:Bool, needsToken:Bool
    let done:(String)->Void
    let field = UITextField(), note = UILabel(), picture = UIImageView()
    private var token = "" { didSet { refresh() } }
    private var mathID = ""
    private let submit = PressFeedbackButton(type:.custom)
    private let retry = PressFeedbackButton(type:.custom)
    private let progress = UIActivityIndicatorView(style:.medium)
    private var request:Task<Void,Never>?
    private var sending = false
    init(api:ChatAPI,status:Object,done:@escaping(String)->Void) {
        self.api = api; self.done = done
        needsMath = status["needsMath"] as? Bool == true; needsToken = status["needsTurnstile"] as? Bool == true && api.host.host == "chat.veloxity.si"
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad(); view.backgroundColor = TideTheme.paper.color
        let close = GlyphButton("xmark","Cancel") { [weak self] in self?.dismiss(animated:true) }
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        view.install(close)
        view.install(scroll)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 16
        scroll.install(stack)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            close.topAnchor.constraint(equalTo:safe.topAnchor,constant:12),
            close.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-16),
            scroll.topAnchor.constraint(equalTo:close.bottomAnchor,constant:12),
            scroll.leadingAnchor.constraint(equalTo:safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo:view.keyboardLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo:scroll.contentLayoutGuide.leadingAnchor,constant:24),
            stack.trailingAnchor.constraint(equalTo:scroll.contentLayoutGuide.trailingAnchor,constant:-24),
            stack.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor,constant:-48),
            stack.topAnchor.constraint(equalTo:scroll.contentLayoutGuide.topAnchor,constant:16),
            stack.bottomAnchor.constraint(equalTo:scroll.contentLayoutGuide.bottomAnchor,constant:-24)
        ])
        let mark = UIImageView(image:glyph("lock.shield",withConfiguration:UIImage.SymbolConfiguration(pointSize:42,weight:.medium)))
        mark.contentMode = .center
        mark.tintColor = TideTheme.controlAccent.color
        stack.addArrangedSubview(mark)
        let heading = label("Verify to unlock",.title)
        heading.accessibilityTraits.insert(.header)
        heading.textAlignment = .center
        stack.addArrangedSubview(heading)
        if needsToken {
            let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
            config.userContentController.add(WeakWidgetHandler(self),name:"verified")
            let widget = WKWebView(frame:.zero,configuration:config); widget.isOpaque = false
            widget.navigationDelegate = secure
            widget.scrollView.isScrollEnabled = false; stack.addArrangedSubview(widget); widget.heightAnchor.constraint(equalToConstant:90).isActive = true
            widget.loadHTMLString("""
                <meta name="viewport" content="width=device-width,initial-scale=1"><style>:root{color-scheme:light dark}</style>
                <div id="widget"></div><script>function ready(){turnstile.render('#widget',{sitekey:'0x4AAAAAAF5xkGnerQK3EKJB',action:'vault_unlock',callback:v=>webkit.messageHandlers.verified.postMessage(v),'expired-callback':()=>webkit.messageHandlers.verified.postMessage('')})}</script>
                <script src="https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit&onload=ready" async defer></script>
                """,baseURL:api.host)
        }
        if needsMath {
            picture.contentMode = .scaleAspectFit
            picture.heightAnchor.constraint(equalToConstant:74).isActive = true
            stack.addArrangedSubview(picture)
            field.accessibilityLabel = L10n.string("accessibility.vault_verification.answer", table: .accessibility)
            field.attributedPlaceholder = NSAttributedString(string:L10n.string("Answer", table: .common),attributes:[.foregroundColor:TideTheme.secondary.color])
            field.backgroundColor = TideTheme.floating.color
            field.font = .preferredFont(forTextStyle:.body)
            field.adjustsFontForContentSizeCategory = true
            field.layer.cornerRadius = 16
            field.layer.cornerCurve = .continuous
            field.textAlignment = .center
            field.heightAnchor.constraint(greaterThanOrEqualToConstant:52).isActive = true
            field.addAction(UIAction { [weak self] _ in self?.refresh() },for:.editingChanged)
            field.addAction(UIAction { [weak self] _ in self?.proceed() },for:.editingDidEndOnExit)
            stack.addArrangedSubview(field)
        }
        note.numberOfLines = 0
        note.textAlignment = .center
        note.textColor = TideTheme.reply.color
        note.font = .preferredFont(forTextStyle:.body)
        note.adjustsFontForContentSizeCategory = true
        stack.addArrangedSubview(note)
        stack.addArrangedSubview(progress)
        for (button,name,symbol) in [(submit,"Continue","lock.open"),(retry,"Try again","arrow.clockwise")] {
            var style = UIButton.Configuration.filled()
            style.title = L10n.string(name, table: .common)
            style.image = glyph(symbol)
            style.imagePadding = 10
            style.cornerStyle = .fixed
            style.background.cornerRadius = 16
            style.baseBackgroundColor = TideTheme.controlAccent.color
            style.baseForegroundColor = TideTheme.onAccent
            style.contentInsets = .init(top:15,leading:16,bottom:15,trailing:16)
            button.configuration = style
            button.accessibilityLabel = L10n.string(name, table: .common)
            stack.addArrangedSubview(button)
        }
        retry.isHidden = true
        submit.addAction(UIAction { [weak self] _ in self?.proceed() },for:.touchUpInside)
        retry.addAction(UIAction { [weak self] _ in self?.loadChallenge() },for:.touchUpInside)
        refresh()
        if needsMath { loadChallenge() }
    }

    override func viewDidDisappear(_ animated:Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { request?.cancel() }
    }

    private func refresh() {
        let loaded = !needsMath || !mathID.isEmpty
        field.isHidden = !loaded
        picture.isHidden = !loaded
        submit.isHidden = !loaded
        submit.isEnabled = loaded && !sending && (!needsToken || !token.isEmpty)
            && (!needsMath || field.text?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty == false)
        note.isHidden = note.text?.isEmpty != false
    }

    private func loadChallenge() {
        request?.cancel()
        retry.isHidden = true
        note.text = nil
        mathID = ""
        field.text = nil
        progress.startAnimating()
        refresh()
        request = Task {
            defer { progress.stopAnimating(); refresh() }
            do {
                let item = try await api.json("vault/math","POST")
                try Task.checkCancellation()
                guard let id = item["id"] as? String, !id.isEmpty, let uri = item["image"] as? String,
                      let comma = uri.firstIndex(of:",") else { throw VaultFormat.invalid }
                let src = String(uri[uri.index(after:comma)...])
                guard let bytes = Data(base64Encoded:src) ?? src.removingPercentEncoding?.data(using:.utf8),
                      let image = UIImage(data:bytes) else { throw VaultFormat.invalid }
                picture.image = image
                mathID = id
            } catch {
                guard !Task.isCancelled else { return }
                note.text = NativeWorkspace.readableError(error)
                retry.isHidden = false
                UIAccessibility.post(notification:.announcement,argument:note.text)
            }
        }
    }
    /// Checks the certificate of everything the widget loads.
    private final class Secure:NSObject,WKNavigationDelegate {
        func webView(_ webView:WKWebView,respondTo challenge:URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition,URLCredential?) { await GuardedLine.answer(challenge) }
    }
    private let secure = Secure()
    func userContentController(_ userContentController:WKUserContentController,didReceive message:WKScriptMessage) {
        if message.frameInfo.isMainFrame, let value = message.body as? String { token = value }
    }
    private func proceed() {
        guard submit.isEnabled else { return }
        sending = true
        note.text = nil
        refresh()
        progress.startAnimating()
        request = Task {
            defer { sending = false; progress.stopAnimating(); refresh() }
            do {
                let data = try await api.json("vault/gate","POST",["turnstileToken":token,"mathId":mathID,"mathAnswer":field.text ?? ""])
                try Task.checkCancellation()
                guard let gate = data["gate"] as? String else { throw VaultFormat.invalid }
                dismiss(animated:true) { self.done(gate) }
            } catch {
                guard !Task.isCancelled else { return }
                note.text = NativeWorkspace.readableError(error)
                retry.isHidden = !needsMath
            }
        }
    }
}
private final class WeakWidgetHandler:NSObject,WKScriptMessageHandler {
    weak var receiver:VaultVerification?
    init(_ owner:VaultVerification){receiver = owner}
    func userContentController(_ userContentController:WKUserContentController,didReceive message:WKScriptMessage) {
        receiver?.userContentController(userContentController,didReceive:message)
    }
}

extension NativeWorkspace {
    func vaultCredential(_ values:Object) {
        if vault.unlocked { vault.lock(); reloadRoom(); return }
        let enrolled = values["enrolled"] as? Bool == true
        func input(_ gate:String) {
            let notice = enrolled ? "Remaining attempts: "+String(values["remaining"] as? Int ?? 0)+(values["willDestroy"] as? Bool == true ? ". The next incorrect attempt erases the vault." : "") : "Use 10–128 characters."
            let submit:(String)->Void = { password in self.run {
                if enrolled { try await self.vault.unlock(password,status:values,gate:gate) } else { try await self.vault.enroll(password) }; try await self.loadRoom()
            } }
            if enrolled,values["passwordKind"] as? String == "file" {
                self.choose("Unlock with key file",["Choose key file"]){ _ in self.keyFile = submit; self.media.documents() }
            } else if enrolled,values["passwordKind"] as? String == "yubikey" {
                self.confirm(notice){ self.run {
                    guard let window = self.view.window else { return }
                    let password = try await AccountAuthenticator(window:window).vaultSecret(values,host:self.api.host)
                    try await self.vault.unlock(password,status:values,gate:gate); try await self.loadRoom()
                } }
            } else { self.prompt(enrolled ? "Unlock vault":"Set vault password",value:"",message:notice,secure:true,submit:submit) }
        }
        if enrolled && (values["needsMath"] as? Bool == true || (values["needsTurnstile"] as? Bool == true && api.host.host == "chat.veloxity.si")) {
            present(VaultVerification(api:api,status:values,done:input),animated:true)
        } else { input("") }
    }
}

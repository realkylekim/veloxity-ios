import UIKit
import StoreKit

// Internal deployments provision a distinct random credential through Managed
// App Configuration. Never derive it from hardware, network or locale data.
enum ManagedAccess: Equatable {
    case unmanaged, invalid, enrolled(String)
    static let header = "X-Veloxity-Managed-Key"
    static let denial = Notification.Name("ManagedDeviceDenied")

    static var current: Self {
        let config = UserDefaults.standard.dictionary(forKey:"com.apple.configuration.managed")
        return Self(config:config)
    }

    init(config:Object?) {
        guard let raw = config?["VeloxityManagedKey"] else { self = .unmanaged; return }
        guard let value = raw as? String, value.utf8.count == 64,
              value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            self = .invalid
            return
        }
        self = .enrolled(value)
    }

    func apply(to request:inout URLRequest) throws {
        if self == .unmanaged { return }
        guard case let .enrolled(key) = self, let url = request.url,
              url.user == nil, url.password == nil, Self.firstParty(url) else {
            throw ChatFault(status:403,message:L10n.string("errors.service_region.device_access_denied", table: .errors))
        }
        request.setValue(key,forHTTPHeaderField:Self.header)
    }

    private static func firstParty(_ url:URL) -> Bool {
        #if DEBUG
        if url.scheme == "http", url.host == "localhost", url.port == Service.chat.port,
           Service.chat.host == "localhost" { return true }
        #endif
        return url.scheme == "https" && [nil,443].contains(url.port)
            && (url.host == "api.veloxity.si" || url.host == "chat.veloxity.si")
    }

    enum Verdict { case allowed, denied, unverified }

    func preflight(_ response:ServiceRegion.Decision?) -> Verdict {
        if self == .invalid || response?.deviceAllowed == false { return .denied }
        if self == .unmanaged || response?.deviceAllowed == true { return .allowed }
        return .unverified
    }

    func permits(_ response:ServiceRegion.Decision?) -> Bool {
        preflight(response) == .allowed
    }

    static func sessionVerdict(status:Int,body:Data) -> Verdict {
        if status == 401 { return .allowed }
        guard let object = try? JSONSerialization.jsonObject(with:body) as? Object else { return .unverified }
        if status == 403, object["code"] as? String == "managed_device_denied" { return .denied }
        guard (200..<300).contains(status), Service.accountID(object) != nil else { return .unverified }
        return .allowed
    }

    // A key can change or disappear while its existing session is still revoked.
    // Check that session with its cookie. Do not post another denial notification
    // from this request, which would cancel the retry handling the first denial.
    static func verifySession() async -> Verdict {
        let api = ChatAPI()
        do {
            var request = try api.request("auth/me")
            request.timeoutInterval = 5
            let (data,response) = try await api.session.data(for:request,delegate:ManagedRedirectGuard.shared)
            guard let http = response as? HTTPURLResponse, http.url == request.url else { return .unverified }
            return sessionVerdict(status:http.statusCode,body:data)
        } catch { return .unverified }
    }
}

// Custom credential headers must never be replayed on a redirect.
final class ManagedRedirectGuard: NSObject, URLSessionTaskDelegate {
    static let shared = ManagedRedirectGuard()
    func urlSession(_ session:URLSession, task:URLSessionTask,
                    willPerformHTTPRedirection response:HTTPURLResponse, newRequest request:URLRequest,
                    completionHandler:@escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum ServiceRegion {
    struct Decision: Decodable {
        let supported:Bool
        let deviceAllowed:Bool?
    }
    static var unavailable: Bool {
        let defaults = UserDefaults.standard
        return defaults.bool(forKey:"regionUnavailable") || defaults.bool(forKey:"storefrontUnavailable")
            || !allowed(store:nil,region:Locale.autoupdatingCurrent.region?.identifier,server:nil)
    }

    // A missing storefront can be transient. Clear an old decision once
    // Console has supplied a fresh response, never just because we are offline.
    static func storeBlocked(store:String?, server:Bool?, previous:Bool) -> Bool {
        guard let store, !store.isEmpty else { return server == nil && previous }
        return !allowed(store:store,region:nil,server:nil)
    }

    static func allowed(store:String?, region:String?, server:Bool?) -> Bool {
        // StoreKit uses alpha-3. The selected system region uses alpha-2.
        // A language preference alone never changes availability.
        server != false && store?.uppercased() != "CHN" && region?.uppercased() != "CN"
    }
}

/// A scene-local cover keeps the underlying chat and fold navigation intact.
@MainActor final class EntryCover {
    private weak var main: UIWindow?
    private var cover: UIWindow?
    private var checking: Task<Void,Never>?
    private var monitor: Task<Void,Never>?
    private var blocked = false
    private var access:ManagedAccess.Verdict = .allowed
    private static let checkSession = "managedSessionNeedsVerification"
    private var pending = false
    private var observer: NSObjectProtocol?
    private var welcome = !UserDefaults.standard.bool(forKey:"welcomeCompleted")

    init(_ window:UIWindow) {
        main = window
        blocked = ServiceRegion.unavailable
        pending = ManagedAccess.current != .unmanaged || UserDefaults.standard.bool(forKey:Self.checkSession)
        show()
        observer = NotificationCenter.default.addObserver(forName:ManagedAccess.denial,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.checking?.cancel()
                self.pending = false
                UserDefaults.standard.set(true,forKey:Self.checkSession)
                self.access = .denied
                self.show()
                (self.cover?.rootViewController as? AccessNotice)?.finishCheck()
            }
        }
        monitor = Task { [weak self] in
            for await _ in Storefront.updates {
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }

    deinit {
        checking?.cancel()
        monitor?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func refresh() {
        checking?.cancel()
        let enrollment = ManagedAccess.current
        checking = Task { [weak self] in
            async let response = Self.status()
            let store = await Storefront.current?.countryCode
            guard let self, !Task.isCancelled else { return }
            let defaults = UserDefaults.standard
            let previous = defaults.bool(forKey:"storefrontUnavailable")
            if ServiceRegion.storeBlocked(store:store,server:nil,previous:previous) {
                defaults.set(true,forKey:"storefrontUnavailable")
                self.blocked = true
                self.show()
            }
            let result = await response
            guard !Task.isCancelled else { return }
            guard enrollment == ManagedAccess.current else { self.refresh(); return }
            self.access = enrollment.preflight(result)
            // A device refusal says nothing about the service region.
            let server = self.access == .allowed ? result?.supported : nil
            defaults.set(ServiceRegion.storeBlocked(store:store,server:server,previous:previous),forKey:"storefrontUnavailable")
            if let server { defaults.set(!server,forKey:"regionUnavailable") }
            self.blocked = ServiceRegion.unavailable
            if self.access == .allowed, !self.blocked, defaults.bool(forKey:Self.checkSession) {
                let verdict = await ManagedAccess.verifySession()
                guard !Task.isCancelled else { return }
                guard enrollment == ManagedAccess.current else { self.refresh(); return }
                self.access = verdict
                if verdict == .allowed { defaults.removeObject(forKey:Self.checkSession) }
            }
            self.pending = false
            self.show()
            (self.cover?.rootViewController as? AccessNotice)?.finishCheck()
        }
    }

    private static func status() async -> ServiceRegion.Decision? {
        if IntelligencePolicy.current == .onDeviceOnly && ManagedAccess.current == .unmanaged
            && !UserDefaults.standard.bool(forKey:checkSession) && !ServiceRegion.unavailable { return nil }
        let api = ChatAPI()
        do {
            var request = try api.request("region/availability")
            request.timeoutInterval = 5
            request.httpShouldHandleCookies = false
            let data = try await api.checked(request)
            return try JSONDecoder().decode(ServiceRegion.Decision.self,from:data)
        } catch { return nil }
    }

    private func show() {
        guard let main, let scene = main.windowScene else { return }
        let restriction: AccessNotice.State?
        if pending { restriction = .checking }
        else if access == .denied { restriction = .denied }
        else if blocked { restriction = .region }
        else { restriction = access == .unverified ? .unverified : nil }
        if restriction == nil && !welcome {
            guard let cover else { return }
            cover.isHidden = true
            cover.windowScene = nil
            self.cover = nil
            main.makeKeyAndVisible()
            return
        }
        if let current = cover?.rootViewController as? AccessNotice, current.state == restriction { return }
        if restriction == nil && cover?.rootViewController is Welcome { return }
        let overlay = cover ?? UIWindow(windowScene:scene)
        cover = overlay
        overlay.windowLevel = .normal+1
        overlay.overrideUserInterfaceStyle = main.overrideUserInterfaceStyle
        if let restriction {
            main.endEditing(true)
            let message = AccessNotice()
            message.state = restriction
            message.retry = { [weak self] in self?.refresh() }
            overlay.rootViewController = message
        } else {
            let intro = Welcome()
            intro.proceed = { [weak self] in
                self?.welcome = false
                self?.show()
            }
            overlay.rootViewController = intro
        }
        overlay.makeKeyAndVisible()
    }
}

private final class AccessNotice: UIViewController {
    enum State { case region, checking, denied, unverified }
    var state:State = .region
    var retry: (() -> Void)?
    private let button = PressFeedbackButton(type:.custom)
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        if state == .checking {
            let progress = UIActivityIndicatorView(style:.large)
            progress.accessibilityLabel = L10n.string("accessibility.service_region.checking_device_access", table: .accessibility)
            view.install(progress)
            NSLayoutConstraint.activate([progress.centerXAnchor.constraint(equalTo:view.centerXAnchor),
                                         progress.centerYAnchor.constraint(equalTo:view.centerYAnchor)])
            progress.startAnimating()
            return
        }
        let symbol = state == .unverified ? "wifi.exclamationmark" : state == .denied ? "lock.shield" : "globe.asia.australia"
        let image = UIImageView(image:UIImage(systemName:symbol,withConfiguration:UIImage.SymbolConfiguration(pointSize:62,weight:.light)))
        image.tintColor = .secondaryLabel
        let title = UILabel()
        title.font = .preferredFont(forTextStyle:.title2)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        title.textAlignment = .center
        switch state {
        case .unverified:
            title.text = L10n.string("errors.service_region.can_t_verify_device_access", table: .errors)
            title.accessibilityIdentifier = "device-unverified"
        case .denied:
            title.text = L10n.string("errors.service_region.device_access_denied", table: .errors)
            title.accessibilityIdentifier = "device-unavailable"
        case .region:
            title.text = L10n.string("errors.chat_api.this_region_is_not_supported", table: .errors)
            title.accessibilityIdentifier = "region-unavailable"
        case .checking: return
        }
        title.accessibilityTraits.insert(.header)
        var config = UIButton.Configuration.tideGlass()
        config.title = L10n.string("errors.service_region.check_again", table: .errors)
        config.image = UIImage(systemName:"arrow.clockwise")
        config.baseForegroundColor = .label
        config.imagePadding = 8
        config.contentInsets = .init(top:14,leading:20,bottom:14,trailing:20)
        button.configuration = config
        button.addAction(UIAction { [weak self] _ in
            self?.button.isEnabled = false
            self?.button.configuration?.showsActivityIndicator = true
            self?.retry?()
        },for:.touchUpInside)
        let stack = UIStackView(arrangedSubviews:[image,title])
        if state == .denied || state == .unverified {
            let detail = UILabel()
            detail.text = state == .unverified
                ? L10n.string("errors.service_region.check_your_connection_and_try", table: .errors)
                : L10n.string("errors.service_region.ask_your_administrator_to_check", table: .errors)
            detail.numberOfLines = 0
            detail.textAlignment = .center
            detail.font = .preferredFont(forTextStyle:.body)
            detail.adjustsFontForContentSizeCategory = true
            detail.textColor = .secondaryLabel
            stack.addArrangedSubview(detail)
            stack.setCustomSpacing(8,after:title)
        }
        stack.addArrangedSubview(button)
        stack.axis = .vertical; stack.alignment = .center; stack.spacing = 24
        let scroll = UIScrollView()
        scroll.contentInsetAdjustmentBehavior = .never
        view.install(scroll)
        scroll.install(stack)
        let safe = view.safeAreaLayoutGuide
        let frame = scroll.frameLayoutGuide
        let content = scroll.contentLayoutGuide
        let fit = content.heightAnchor.constraint(equalTo:frame.heightAnchor)
        fit.priority = .defaultLow
        let width = stack.widthAnchor.constraint(equalToConstant:372)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo:safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            scroll.topAnchor.constraint(equalTo:safe.topAnchor),
            scroll.bottomAnchor.constraint(equalTo:safe.bottomAnchor),
            content.widthAnchor.constraint(equalTo:frame.widthAnchor),
            content.heightAnchor.constraint(greaterThanOrEqualTo:frame.heightAnchor), fit,
            stack.centerXAnchor.constraint(equalTo:content.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo:content.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo:content.topAnchor,constant:24),
            stack.widthAnchor.constraint(lessThanOrEqualTo:frame.widthAnchor,constant:-40), width
        ])
    }

    func finishCheck() {
        button.configuration?.showsActivityIndicator = false
        button.isEnabled = true
    }
}

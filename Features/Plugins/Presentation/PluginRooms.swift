import UIKit
import SafariServices
import AuthenticationServices

typealias RoomSymbol = (name: String, color: UIColor)

extension NativeWorkspace {
    func section(_ title: String, detail: String = "") -> Row {
        Row(title: title, roomCell: { CatalogCell(title, detail: detail, icon: nil) })
    }

    func item(_ title: String, _ detail: String = "", icon: RoomSymbol, trailing: String? = nil,
                      menu: [PaletteItem]? = nil, action: (() -> Void)? = nil) -> Row {
        Row(title: title, detail: detail, action: action, menu: menu, roomCell: {
            CatalogCell(title, detail: detail, icon: icon, trailing: trailing, actionable: action != nil)
        })
    }

    private func builtInPlugins(allowSkills:Bool) {
        heading.text = L10n.string("Plugins", table: .common)
        let fromSettings = pluginsFromSettings
        if fromSettings { settingsBackButton() } else { buttons([]) }
        rows = ComposerPlugin.allCases.map { tool in
            Row(title:tool.title, detail:tool.purpose, action:{ [weak self] in self?.openPlugin(tool.rawValue) }, roomCell:{
                CatalogCell(tool.title, detail:tool.purpose, icon:(tool.symbol,.label), actionable:true, sketch:tool.sketch)
            })
        }
        if !fromSettings && allowSkills {
            let name = L10n.string("Skills", table: .common), place = L10n.string("common.plugin_rooms.marketplace", table: .common)
            rows.append(Row(title:name, detail:place, action:{ [weak self] in self?.openSettingsPanel("Skills", fromPlugins: true) }, roomCell:{
                CatalogCell(name, detail:place, icon:("square.grid.2x2",.label), actionable:true, sketch:.skills)
            }))
        }
    }

    // A signed-out visitor can browse public websites. No account status, grants,
    // agent actions or credentials are inferred from an ordinary browser session.
    func showPublicConnections(restricted:Bool) {
        builtInPlugins(allowSkills:HybridRuntime.requiresDevice)
        if HybridRuntime.requiresDevice {
            table.reloadData()
            refreshEmptyState()
            return
        }
        rows.append(section(L10n.string("common.plugin_rooms.connections", table: .common), detail: restricted
            ? L10n.string("common.plugin_rooms.this_account_cannot_use_chat", table: .common)
            : L10n.string("common.plugin_rooms.visit_a_website_or_sign", table: .common)))
        for service in Connection.allCases {
            rows.append(connectionRow(service, name:service.title, hint:"", state:L10n.string("common.plugin_rooms.open_website", table: .common),
                external:true, action:{ [weak self] in self?.present(SFSafariViewController(url:service.website),animated:true) }))
        }
        if !restricted {
            rows.append(item(L10n.string("Sign in", table: .common),icon:("person.crop.circle",.label)) { [weak self] in self?.presentSignIn() })
        }
        table.reloadData()
        refreshEmptyState()
    }

    private func connectionRow(_ service:Connection, name:String, hint:String, state:String?, external:Bool,
                                menu:[PaletteItem]? = nil, action:(()->Void)?) -> Row {
        let id = service.rawValue
        let actionable = action != nil
        return Row(title:name, detail:hint, action:action, menu:menu, roomCell:{
            let cell = CatalogCell(name, detail:hint, icon:Self.providerSymbol(id),
                trailing:state, actionable:actionable, image:service.logo, external:external)
            cell.accessibilityIdentifier = "connection-" + id
            cell.isAccessibilityElement = true
            cell.accessibilityLabel = name
            cell.accessibilityValue = [hint, state ?? L10n.string("accessibility.dot_watch_app.disabled", table: .accessibility)].filter { !$0.isEmpty }.joined(separator:", ")
            if external { cell.accessibilityTraits = .link }
            if !actionable { cell.accessibilityTraits.insert(.notEnabled) }
            return cell
        })
    }

    func loadPlugins() async throws {
        if deviceRoom { showPublicConnections(restricted:false); return }
        if user["id"] == nil { showPublicConnections(restricted:false); return }
        if ["REVIEW","SUSPENDED","FROZEN"].contains(user["status"] as? String ?? "") {
            showPublicConnections(restricted:true)
            return
        }
        let data = try await api.json("connectors")
        try Task.checkCancellation()
        builtInPlugins(allowSkills:true)
        let permitted = data["personalAllowed"] as? Bool ?? true
        let providers = data["personal"] as? [Object] ?? []
        if !providers.isEmpty {
            rows.append(section(L10n.string("common.plugin_rooms.connections", table: .common), detail: permitted ? "" :
                L10n.string("common.plugin_rooms.your_organization_disabled_personal_connec", table: .common)))
        }
        for provider in providers {
            guard let id = provider["provider"] as? String, let service = Connection(rawValue:id) else { continue }
            let name = provider["title"] as? String ?? id
            let path = "connectors/" + id
            let connected = provider["status"] as? String == "connected"
            let saved = connected || provider["hasSecret"] as? Bool == true
            let hint = provider["label"] as? String ?? ""
            let canAuthorize = provider["oauthAvailable"] as? Bool == true
            let web = L10n.string("common.plugin_rooms.open_website", table: .common)
            let state = connected ? L10n.string("common.plugin_rooms.connected", table: .common) : saved ? L10n.string("Disabled", table: .common) :
                canAuthorize ? L10n.string("Connect", table: .common) : web
            let visit: () -> Void = { [weak self] in
                self?.present(SFSafariViewController(url:service.website), animated:true)
            }
            let connect: () -> Void = { [weak self] in self?.authorize(service) }
            var menu = [PaletteItem(web, icon:"safari", perform:visit)]
            if saved {
                menu.append(PaletteItem(connected ? "Disable" : "Enable") { [weak self] in self?.mutate(path,"PATCH",["enabled":!connected]) })
                if canAuthorize {
                    menu.append(PaletteItem(L10n.string("common.plugin_desk.reconnect", table: .common), icon:"link", perform:connect))
                }
                menu.append(PaletteItem("Disconnect", destructive:true) { [weak self] in
                    self?.confirm(L10n.format("common.plugin_rooms.disconnect", table: .common, String(describing: name))) { [weak self] in self?.mutate(path,"DELETE",nil) }
                })
            }
            let configure: () -> Void = { [weak self] in
                guard let self else { return }
                if saved { ActionPalette(name, detail:hint, items:menu).show(in:self) }
                else if canAuthorize { connect() }
                else { visit() }
            }
            rows.append(connectionRow(service, name:name, hint:hint, state:permitted ? state : nil,
                external:permitted && !saved && !canAuthorize, menu:permitted && (saved || canAuthorize) ? menu : nil,
                action:permitted ? configure : nil))
        }
        if let grants = data["grants"] as? [Object], !grants.isEmpty {
            rows.append(section(L10n.string("common.plugin_rooms.shared_by_your_organization", table: .common)))
            for grant in grants {
                guard let title = grant["title"] as? String else { continue }
                let id = grant["provider"] as? String ?? ""
                let tenant = grant["tenant"] as? String ?? ""
                rows.append(Row(title:title, detail:tenant, roomCell:{
                    CatalogCell(title, detail:tenant, icon:Self.providerSymbol(id), image:Connection(rawValue:id)?.logo)
                }))
            }
        }
    }

    private func authorize(_ service:Connection) {
        let path = "connectors/" + service.rawValue
        let ticket = generation
        run { [weak self] in
            guard let self else { return }
            let grant = try await self.api.json(path + "/authorize","POST",[:])
            try Task.checkCancellation()
            guard ticket == self.generation, let window = self.view.window else { return }
            let failure = ChatFault(status:400,message:L10n.string("errors.plugin_rooms.couldn_t_connect_try_again", table: .errors))
            guard let raw = grant["url"] as? String, let url = URL(string:raw),
                  let state = grant["state"] as? String, service.accepts(url,state:state) else { throw failure }
            let anchor = ConnectionAnchor(window)
            let session = ASWebAuthenticationSession(url:url,callbackURLScheme:WebLogin.scheme) { [weak self, anchor] callback,error in
                _ = anchor
                Task { @MainActor in
                    guard let self, self.generation == ticket else { return }
                    if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { return }
                    guard let callback, let code = Connection.code(callback,state:state) else {
                        self.status.text = failure.message
                        return
                    }
                    self.run {
                        _ = try await self.api.json(path + "/exchange","POST",["state":state,"code":code])
                        try Task.checkCancellation()
                        try await self.loadRoom()
                    }
                }
            }
            session.presentationContextProvider = anchor
            session.prefersEphemeralWebBrowserSession = true
            guard session.start() else { throw failure }
        }
    }

    private static func providerSymbol(_ id: String) -> RoomSymbol {
        switch id {
        case "gmail": ("envelope.fill", .systemRed)
        case "google_calendar": ("calendar", .systemBlue)
        case "google_drive": ("externaldrive.fill", .systemGreen)
        case "github": ("chevron.left.forwardslash.chevron.right", .label)
        case "microsoft_teams": ("person.2.fill", .systemIndigo)
        case "outlook_calendar": ("calendar.badge.clock", .systemCyan)
        case "linear": ("circle.lefthalf.filled", .label)
        default: ("link", .systemTeal)
        }
    }

    var deviceRoom:Bool { archive?.attachments.owner == HybridRuntime.deviceSpace || HybridRuntime.requiresDevice }
    func editSkill(_ id:String,enabled:Bool?) {
        guard deviceRoom else { mutate("skills/"+id,enabled == nil ? "DELETE":"PATCH",enabled.map { ["enabled":$0] }); return }
        do {
            try DeviceSkills.change(id,enabled:enabled)
            TouchFeedback.shared.play(.confirm)
            reloadRoom()
        } catch { status.text = error.localizedDescription }
    }

    func presentSkill(_ entry: SkillSource?) {
        let page = SkillInspector(entry:entry, api:api)
        page.local = deviceRoom
        let ticket = generation
        page.installed = { [weak self] in
            guard let self, self.generation == ticket, self.destination == .settings, self.settingsPage == "Skills" else { return }
            self.reloadRoom()
        }
        let nav = UINavigationController(rootViewController:page)
        nav.modalPresentationStyle = .formSheet
        nav.sheetPresentationController?.prefersGrabberVisible = true
        present(nav, animated:true)
    }
}

private final class ConnectionAnchor:NSObject, ASWebAuthenticationPresentationContextProviding {
    let window:UIWindow
    init(_ window:UIWindow) { self.window = window }
    func presentationAnchor(for session:ASWebAuthenticationSession) -> ASPresentationAnchor { window }
}

enum Connection:String, CaseIterable {
    case gmail, google_calendar, google_drive, github, microsoft_teams, outlook_calendar, linear

    var title:String {
        switch self {
        case .gmail: "Gmail"
        case .google_calendar: "Google Calendar"
        case .google_drive: "Google Drive"
        case .github: "GitHub"
        case .microsoft_teams: "Microsoft Teams"
        case .outlook_calendar: "Outlook Calendar"
        case .linear: "Linear"
        }
    }

    var website:URL {
        let link:String = switch self {
        case .gmail: "https://mail.google.com/"
        case .google_calendar: "https://calendar.google.com/"
        case .google_drive: "https://drive.google.com/"
        case .github: "https://github.com/"
        case .microsoft_teams: "https://www.microsoft.com/en-us/microsoft-teams/log-in"
        case .outlook_calendar: "https://outlook.office.com/calendar/"
        case .linear: "https://linear.app/login"
        }
        return URL(string:link)!
    }

    @MainActor var logo:UIImage? {
        UIImage(named:"Connector-" + rawValue)?.withRenderingMode(self == .github || self == .linear ? .alwaysTemplate : .alwaysOriginal)
    }

    func accepts(_ url:URL, state:String) -> Bool {
        let endpoint:String = switch self {
        case .gmail,.google_calendar,.google_drive: "https://accounts.google.com/o/oauth2/v2/auth"
        case .github: "https://github.com/login/oauth/authorize"
        case .microsoft_teams,.outlook_calendar: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"
        case .linear: "https://linear.app/oauth/authorize"
        }
        guard state.utf8.count == 43, var parts = URLComponents(url:url,resolvingAgainstBaseURL:false),
              let query = parts.queryItems else { return false }
        parts.query = nil
        func value(_ name:String) -> [String?] { query.filter { $0.name == name }.map(\.value) }
        return parts.string == endpoint && value("state") == [state] &&
            value("redirect_uri") == ["https://chat.veloxity.si/api/connector-return"] &&
            value("code_challenge_method") == ["S256"] && value("response_type") == ["code"]
    }

    static func code(_ url:URL, state:String) -> String? {
        guard var parts = URLComponents(url:url,resolvingAgainstBaseURL:false),
              let query = parts.queryItems, query.count == 2 else { return nil }
        parts.query = nil
        guard parts.string == WebLogin.scheme + "://connector",
              query.first(where:{$0.name == "state"})?.value == state,
              let code = query.first(where:{$0.name == "code"})?.value,
              !code.isEmpty, code.utf8.count <= 8192 else { return nil }
        return code
    }
}

final class CatalogCell: UITableViewCell {
    init(_ title:String, detail:String, icon:RoomSymbol?, trailing:String? = nil, actionable:Bool = false, image:UIImage? = nil, external:Bool = false, sketch:InkSketch.Kind? = nil) {
        super.init(style:.default, reuseIdentifier:nil)
        backgroundColor = .clear
        setWorkspaceSelection(actionable)
        let heading = icon == nil
        let name = UILabel()
        name.text = title
        name.textColor = TideTheme.ink.color
        name.adjustsFontForContentSizeCategory = true
        name.numberOfLines = 0
        name.font = heading ? TideTheme.serif(20,.regular,.title3)
            : UIFontMetrics(forTextStyle:.body).scaledFont(for:.face(ofSize:17,weight:.medium))
        let copy = UIStackView(arrangedSubviews:[name])
        copy.axis = .vertical
        copy.spacing = 3
        if !detail.isEmpty {
            let description = UILabel()
            description.text = detail
            description.font = .face(forTextStyle:.subheadline)
            description.textColor = TideTheme.secondary.color
            description.adjustsFontForContentSizeCategory = true
            description.numberOfLines = actionable ? 2 : 0
            copy.addArrangedSubview(description)
        }
        let line = UIStackView()
        contentView.install(line)
        line.alignment = .center
        line.spacing = 16
        if let sketch {
            line.addArrangedSubview(InkSketch(sketch,side:56))
        } else if let icon {
            let badge = UIImageView()
            badge.contentMode = .center
            badge.tintColor = TideTheme.ink.color
            badge.image = image ?? UIImage(icon:icon.name.replacingOccurrences(of:".fill",with:""),
                                           withConfiguration:UIImage.SymbolConfiguration(pointSize:20,weight:.regular))
            badge.widthAnchor.constraint(equalToConstant:32).isActive = true
            badge.heightAnchor.constraint(equalToConstant:36).isActive = true
            line.addArrangedSubview(badge)
        }
        line.addArrangedSubview(copy)
        if let trailing {
            let value = UILabel()
            value.font = .face(forTextStyle:.footnote)
            value.textColor = TideTheme.reply.color
            value.adjustsFontForContentSizeCategory = true
            value.text = trailing
            value.numberOfLines = 0
            if traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
                copy.addArrangedSubview(value)
            } else {
                line.addArrangedSubview(value)
                value.setContentHuggingPriority(.required, for:.horizontal)
                value.widthAnchor.constraint(lessThanOrEqualTo:contentView.widthAnchor,multiplier:0.32).isActive = true
            }
        }
        if actionable {
            let symbol = UIImage(icon:external ? "arrow.up.right" : "chevron.forward", withConfiguration:UIImage.SymbolConfiguration(pointSize:12, weight:.semibold))
            let mark = UIImageView(image:symbol)
            mark.tintColor = .tertiaryLabel
            mark.setContentHuggingPriority(.required, for:.horizontal)
            mark.setContentCompressionResistancePriority(.required, for:.horizontal)
            if let last = line.arrangedSubviews.last, trailing != nil { line.setCustomSpacing(6, after:last) }
            line.addArrangedSubview(mark)
        }
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo:contentView.leadingAnchor, constant:24),
            line.trailingAnchor.constraint(equalTo:contentView.trailingAnchor, constant:-24),
            line.topAnchor.constraint(equalTo:contentView.topAnchor, constant:heading ? 28 : 11),
            line.bottomAnchor.constraint(equalTo:contentView.bottomAnchor, constant:heading ? -8 : -11)
        ])
        if heading { accessibilityTraits.insert(.header) }
        if actionable { accessibilityTraits.insert(.button) }
    }
    required init?(coder:NSCoder) { fatalError() }

}

enum ComposerPlugin:String, CaseIterable {
    case image, research, search, study

    var title:String {
        switch self {
        case .image: L10n.string("Create image", table: .common)
        case .research: L10n.string("Deep research", table: .common)
        case .search: L10n.string("Search", table: .common)
        case .study: L10n.string("Study", table: .common)
        }
    }

    var purpose:String {
        switch self {
        case .image: L10n.string("common.plugin_desk.describe_the_image", table: .common)
        case .research: L10n.string("common.plugin_desk.what_should_i_investigate", table: .common)
        case .search: L10n.string("common.plugin_desk.what_do_you_want_to", table: .common)
        case .study: L10n.string("common.plugin_desk.choose_a_topic_to_practise", table: .common)
        }
    }

    var sketch:InkSketch.Kind {
        switch self {
        case .image: .image
        case .research: .research
        case .search: .search
        case .study: .study
        }
    }

    var symbol:String {
        switch self {
        case .image: "photo.fill"
        case .research: "telescope"
        case .search: "globe"
        case .study: "book.fill"
        }
    }

    var tint:UIColor {
        switch self {
        case .image: .systemCyan
        case .research: .systemBlue
        case .search: .systemTeal
        case .study: .systemOrange
        }
    }

    @MainActor var artwork:UIImage? {
        switch self {
        case .image: Self.landscape
        case .research: Self.scope
        case .search: UIImage(icon:"globe",withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.medium))?.withTintColor(.systemCyan,renderingMode:.alwaysOriginal)
        case .study: Self.book
        }
    }

    @MainActor static let book = UIGraphicsImageRenderer(size:CGSize(width:24,height:24)).image { context in
        let canvas = context.cgContext
        UIColor.systemOrange.setFill()
        UIBezierPath(roundedRect:CGRect(x:1,y:5,width:22,height:16),cornerRadius:1.8).fill()
        for side in [1,-1] {
            canvas.saveGState()
            canvas.translateBy(x:12,y:0)
            canvas.scaleBy(x:CGFloat(side),y:1)
            UIColor(red:1,green:0.97,blue:0.91,alpha:1).setFill()
            canvas.move(to:CGPoint(x:0.4,y:5))
            canvas.addQuadCurve(to:CGPoint(x:9.2,y:3.4),control:CGPoint(x:4,y:2))
            canvas.addLine(to:CGPoint(x:9.2,y:18.2))
            canvas.addQuadCurve(to:CGPoint(x:0.4,y:20),control:CGPoint(x:4,y:17))
            canvas.fillPath()
            canvas.restoreGState()
        }
    }

    @MainActor static let scope = UIGraphicsImageRenderer(size:CGSize(width:26,height:26)).image { context in
        let canvas = context.cgContext
        canvas.setLineCap(.round)
        canvas.setStrokeColor(UIColor.systemBlue.cgColor)
        canvas.setLineWidth(2.2)
        for foot in [CGPoint(x:8,y:23),CGPoint(x:17,y:23)] {
            canvas.move(to:CGPoint(x:12.5,y:14))
            canvas.addLine(to:foot)
            canvas.strokePath()
        }
        canvas.translateBy(x:12.5,y:11)
        canvas.rotate(by:-0.42)
        for (frame,color) in [(CGRect(x:-12,y:-2,width:8,height:4),UIColor.systemIndigo),
                              (CGRect(x:-8,y:-3.5,width:11,height:7),UIColor.systemCyan),
                              (CGRect(x:-2,y:-5.5,width:12,height:11),UIColor.systemBlue)] {
            color.setFill()
            UIBezierPath(roundedRect:frame, cornerRadius:1.6).fill()
        }
        canvas.setStrokeColor(UIColor.systemIndigo.cgColor)
        canvas.move(to:CGPoint(x:9,y:-5))
        canvas.addLine(to:CGPoint(x:9,y:5))
        canvas.strokePath()
    }

    @MainActor static let landscape = UIGraphicsImageRenderer(size:CGSize(width:24,height:24)).image { context in
        let canvas = context.cgContext
        UIBezierPath(roundedRect:CGRect(x:1,y:1,width:22,height:22), cornerRadius:5).addClip()
        UIColor.systemCyan.setFill()
        canvas.fill(CGRect(x:1,y:1,width:22,height:22))
        UIColor.systemYellow.setFill()
        canvas.fillEllipse(in:CGRect(x:14,y:4,width:6,height:6))
        UIColor.white.setFill()
        canvas.move(to:CGPoint(x:0,y:18))
        canvas.addQuadCurve(to:CGPoint(x:13,y:14),control:CGPoint(x:7,y:6))
        canvas.addLine(to:CGPoint(x:24,y:24))
        canvas.addLine(to:CGPoint(x:0,y:24))
        canvas.fillPath()
    }
}

final class SkillInspector: UIViewController, UITextViewDelegate, UITextFieldDelegate {
    private let entry: SkillSource?
    private let api: ChatAPI
    private let name = UITextField()
    private let editor = UITextView()
    private let example = UILabel()
    private let scroll = UIScrollView()
    private let submit = PressFeedbackButton(type:.custom)
    private let feedback = UILabel()
    private var task: Task<Void, Never>?
    private var loaded = false
    var local = false
    var installed: (() -> Void)?

    init(entry:SkillSource?, api:ChatAPI) {
        self.entry = entry
        self.api = api
        super.init(nibName:nil, bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = entry?.name ?? L10n.string("Add skill", table: .common)
        view.backgroundColor = TideTheme.paper.color
        navigationItem.leftBarButtonItem = UIBarButtonItem(icon:"xmark",L10n.string("Close",table:.common)) { [weak self] in self?.dismiss(animated:true) }
        if let entry {
            navigationItem.rightBarButtonItem = UIBarButtonItem(image:UIImage(icon:"safari"), primaryAction:UIAction(title:L10n.string("common.plugin_rooms.view_source", table: .common)) { [weak self] _ in
                self?.present(SFSafariViewController(url:entry.webURL), animated:true)
            })
        }
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        view.install(scroll)
        scroll.tidePageEdges()
        scroll.install(stack)
        scroll.keyboardDismissMode = .interactive
        scroll.contentInsetAdjustmentBehavior = .never
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo:safe.topAnchor),
            scroll.leadingAnchor.constraint(equalTo:safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo:view.keyboardLayoutGuide.topAnchor),
            stack.topAnchor.constraint(equalTo:scroll.contentLayoutGuide.topAnchor,constant:18),
            stack.leadingAnchor.constraint(equalTo:scroll.contentLayoutGuide.leadingAnchor,constant:20),
            stack.trailingAnchor.constraint(equalTo:scroll.contentLayoutGuide.trailingAnchor,constant:-20),
            stack.bottomAnchor.constraint(equalTo:scroll.contentLayoutGuide.bottomAnchor,constant:-20),
            stack.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor,constant:-40)
        ])
        func heading(_ text:String) {
            let title = UILabel()
            title.text = text
            title.font = .face(forTextStyle:.headline)
            title.numberOfLines = 0
            title.adjustsFontForContentSizeCategory = true
            title.accessibilityTraits.insert(.header)
            stack.addArrangedSubview(title)
            stack.setCustomSpacing(8, after:title)
        }
        if let entry {
            heading(entry.credit)
        } else {
            let nameLabel = L10n.string("common.plugin_rooms.skill_name", table: .common)
            heading(nameLabel)
            name.accessibilityLabel = nameLabel
            name.accessibilityIdentifier = "skill.name"
            name.attributedPlaceholder = NSAttributedString(string:L10n.string("common.plugin_rooms.e_g_meeting_notes", table: .common),attributes:[.foregroundColor:TideTheme.secondary.color])
            name.font = .face(forTextStyle:.body)
            name.adjustsFontForContentSizeCategory = true
            name.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.065)
            name.layer.cornerRadius = 15
            name.layer.cornerCurve = .continuous
            name.leftView = UIView(frame:CGRect(x:0,y:0,width:16,height:1))
            name.leftViewMode = .always
            name.clearButtonMode = .whileEditing
            name.autocorrectionType = .no
            name.autocapitalizationType = .none
            name.returnKeyType = .next
            name.delegate = self
            name.addTarget(self,action:#selector(validateDraft),for:.editingChanged)
            name.heightAnchor.constraint(greaterThanOrEqualToConstant:50).isActive = true
            stack.addArrangedSubview(name)
            stack.setCustomSpacing(24, after:name)
            heading(L10n.string("Instructions", table: .common))
            example.font = .face(forTextStyle:.body)
            example.adjustsFontForContentSizeCategory = true
            example.text = L10n.string("common.plugin_rooms.summarize_the_discussion_list_decisions", table: .common)
            example.textColor = TideTheme.secondary.color
            example.isAccessibilityElement = false
            example.numberOfLines = 0
            editor.install(example)
            NSLayoutConstraint.activate([
                example.topAnchor.constraint(equalTo:editor.frameLayoutGuide.topAnchor,constant:16),
                example.leadingAnchor.constraint(equalTo:editor.frameLayoutGuide.leadingAnchor,constant:17),
                example.trailingAnchor.constraint(equalTo:editor.frameLayoutGuide.trailingAnchor,constant:-17)
            ])
        }
        editor.delegate = self
        editor.accessibilityIdentifier = "skill.instructions"
        editor.isEditable = entry == nil
        editor.accessibilityLabel = L10n.string("accessibility.plugin_rooms.skill_instructions", table: .accessibility)
        editor.font = .face(forTextStyle:.body)
        editor.adjustsFontForContentSizeCategory = true
        editor.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.065)
        stack.addArrangedSubview(editor)
        let proportional = editor.heightAnchor.constraint(equalTo:view.heightAnchor,multiplier:entry == nil ? 0.28 : 0.59)
        proportional.priority = .defaultHigh
        proportional.isActive = true
        editor.heightAnchor.constraint(greaterThanOrEqualToConstant:164).isActive = true
        if entry == nil {
            editor.heightAnchor.constraint(greaterThanOrEqualTo:example.heightAnchor,constant:38).isActive = true
        }
        editor.layer.cornerRadius = 18
        editor.layer.cornerCurve = .continuous
        editor.textContainerInset = .init(top:16,left:12,bottom:16,right:12)
        editor.smartQuotesType = .no
        editor.smartDashesType = .no
        editor.keyboardDismissMode = .interactive
        feedback.numberOfLines = 0
        feedback.font = .face(forTextStyle:.footnote)
        feedback.adjustsFontForContentSizeCategory = true
        feedback.textColor = TideTheme.secondary.color
        feedback.setContentCompressionResistancePriority(.required,for:.vertical)
        stack.addArrangedSubview(feedback)
        submit.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if loaded { install() } else { fetch() }
        }, for:.touchUpInside)
        submit.accessibilityIdentifier = "skill.install"
        submit.heightAnchor.constraint(greaterThanOrEqualToConstant:48).isActive = true
        stack.addArrangedSubview(submit)
        fetch()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if navigationController?.isBeingDismissed == true || isBeingDismissed { task?.cancel() }
    }

    func textFieldShouldReturn(_ textField:UITextField) -> Bool {
        editor.becomeFirstResponder()
        return false
    }

    func textViewDidBeginEditing(_ textView:UITextView) {
        scroll.scrollRectToVisible(editor.convert(editor.bounds,to:scroll).insetBy(dx:0,dy:-8),animated:!UIAccessibility.isReduceMotionEnabled)
    }

    func textViewDidChange(_ textView:UITextView) { validateDraft() }
    @objc private func validateDraft() { render() }

    private var draft:(title:String,body:String,error:String?) {
        let body = editor.text.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
            .trimmingCharacters(in:.whitespacesAndNewlines)
        let fallback = name.text?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
        let title = SkillSource.name(in:body, fallback:fallback)
        var instructions = body[...]
        if body.hasPrefix("---\n") {
            guard let delimiter = body.dropFirst(3).range(of:"\n---") else {
                return (title,body,L10n.string("common.plugin_rooms.close_the_metadata_with_a", table: .common))
            }
            instructions = body[delimiter.upperBound...]
        }
        let error:String?
        if title.utf16.count > 80 {
            error = L10n.string("common.plugin_rooms.use_a_name_of_80", table: .common)
        } else if title.contains("/") || title.contains("\\") || title.lowercased() == "skill" {
            error = L10n.string("common.plugin_rooms.use_a_specific_name_without", table: .common)
        } else if body.utf16.count > 65535 || body.contains("\0") {
            error = L10n.string("common.plugin_rooms.use_plain_text_up_to", table: .common)
        } else if instructions.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            error = L10n.string("common.plugin_rooms.add_instructions_for_this_skill", table: .common)
        } else if title.isEmpty {
            error = L10n.string("common.plugin_rooms.add_a_name_above_or", table: .common)
        } else {
            error = nil
        }
        return (title,body,error)
    }

    private func render(busy:Bool = false, error:String? = nil) {
        let value = loaded ? draft : nil
        let validation = value?.error
        let error = error ?? (editor.text.isEmpty ? nil : validation)
        example.isHidden = !editor.text.isEmpty
        name.isEnabled = !busy
        if editor.isEditable != (!busy && entry == nil) { editor.isEditable = !busy && entry == nil }
        let imported = value.flatMap { draft -> String? in
            guard entry == nil, draft.body.hasPrefix("---\n"), !draft.title.isEmpty,
                  draft.title != name.text?.trimmingCharacters(in:.whitespacesAndNewlines) else { return nil }
            return L10n.format("common.plugin_rooms.skill_md_sets_the_name", table: .common, String(describing: draft.title))
        }
        feedback.text = error ?? imported ?? (entry == nil ? L10n.string("common.plugin_rooms.enter_markdown_or_paste_a", table: .common) :
            L10n.string("common.plugin_rooms.review_before_installing_only_instructions", table: .common))
        feedback.textColor = error == nil ? TideTheme.secondary.color : .systemRed
        let invalid = validation != nil && !busy
        var config = UIButton.Configuration.tideGlass(primary:!invalid)
        config.baseForegroundColor = invalid ? TideTheme.secondary.color : TideTheme.onAccent
        if !invalid { config.baseBackgroundColor = TideTheme.controlAccent.color }
        config.title = loaded || busy ? L10n.string("common.plugin_rooms.install_skill", table: .common) : L10n.string("Retry", table: .common)
        config.imagePadding = 8
        config.showsActivityIndicator = busy
        config.image = UIImage(icon:loaded ? "arrow.down.to.line" : "arrow.clockwise")
        submit.configuration = config
        submit.isEnabled = !busy && validation == nil
    }

    private func fetch() {
        guard let entry else { loaded = true; render(); return }
        render(busy:true)
        task = Task { [weak self] in
            do {
                let body = try await entry.fetch()
                try Task.checkCancellation()
                self?.editor.text = body
                self?.loaded = true
                self?.render()
            } catch { if !Task.isCancelled { self?.render(error:NativeWorkspace.readableError(error)) } }
        }
    }

    private func install() {
        let (title,body,issue) = draft
        guard issue == nil else { render(error:issue); return }
        view.endEditing(true)
        navigationController?.isModalInPresentation = true
        navigationItem.leftBarButtonItem?.isEnabled = false
        render(busy:true)
        let source = entry?.format ?? "auto"
        task = Task {
            defer {
                navigationController?.isModalInPresentation = false
                navigationItem.leftBarButtonItem?.isEnabled = true
            }
            do {
                if local {
                    try DeviceSkills.add(entry?.name ?? title,body:body,symbol:entry?.symbol,kind:entry?.kind)
                    TouchFeedback.shared.play(.success)
                    dismiss(animated:true,completion:installed)
                    return
                }
                let latest = try await api.json("skills")
                let owned = latest["skills"] as? [Object] ?? []
                if owned.contains(where:{ ($0["name"] as? String)?.lowercased() == title.lowercased() }) {
                    render(error:L10n.string("common.plugin_rooms.that_skill_is_already_installed", table: .common))
                    return
                }
                let result = try await api.json("skills","POST",["filename":title+".md","body":body,"source":source])
                guard result["id"] is String else { throw ChatFault(status:0,message:L10n.string("errors.plugin_rooms.couldn_t_confirm_installation", table: .errors)) }
                TouchFeedback.shared.play(.success)
                dismiss(animated:true,completion:installed)
            } catch { render(error:NativeWorkspace.readableError(error)) }
        }
    }
}

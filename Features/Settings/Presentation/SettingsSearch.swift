import UIKit

/// Finds a setting by name from the first page, wherever it lives.
@MainActor final class SettingsFinder:NSObject,UITextFieldDelegate {
    /// Where each setting is. Pages that are missing from the first page, such
    /// as account pages for a guest, are left out of the results.
    static let index:[(page:String,names:[String])] = [
        ("General",["Start screen","Language & Region","Auto-correct spelling","Haptic feedback","Haptic Lab"]),
        ("Appearance",["settings.next.theme","Accent color","settings.next.font","settings.next.size"]),
        ("Preferences",["Reply style","Instructions","Saved memory","Use saved memory","Follow replies","Show reply costs","Format Markdown"]),
        ("Intelligence",["Local models","Automatic titles","Inline replies","Conversation privacy","Personal Intelligence","Offline libraries"]),
        ("Browsing",["Search engine","Allowed sites","Blocked sites","Private browsing","Cookies"]),
        ("Computer",["Add a computer","Activity","Each Dot","Limits"]),
        ("Voice",["Read voice replies aloud","settings.voice.quality.title","Speech rate","Microphone and speech recognition"]),
        ("Usage and limits",["Monthly usage","Credits"]),
        ("Account",["Display name","Language"]),
        ("Notifications",["Scheduled","Manage notifications"]),
        ("Privacy and data",["settings.next.stored","Shared links","settings.next.erase","settings.next.improve","settings.next.personal",
                             "Export conversations","Import conversations","Delete all conversations"]),
        ("Security and login",["Verification code","Manage sign-in methods","settings.next.devices","settings.next.devices.others"]),
        ("Vault",["common.workspace_tests.icloud_backup","Sync conversations"])
    ]
    static func label(_ key:String) -> String {
        key.hasPrefix("settings.") ? L10n.string(key, table:.settings) :
            key == "Personal Intelligence" ? words(key) : ["Computer","Add a computer","Activity","Each Dot","Limits"].contains(key) ? ComputerAgent.say(key) : ["Browsing","Offline libraries","Search engine","Allowed sites","Blocked sites","Private browsing","Cookies"].contains(key) ? BrowserAgent.say(key) : key == "Language & Region" ? L10n.string("settings.language.section_title", table:.settings) : L10n.string(key, table:.common)
    }

    /// Names that start with the words come first, then names that contain them, then everything on a matching page.
    static func matches(_ term:String,in entries:[(name:String,page:String)]) -> [Int] {
        let term = term.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        let options:String.CompareOptions = [.caseInsensitive,.diacriticInsensitive,.widthInsensitive]
        return entries.indices.compactMap { index -> (Int,Int)? in
            let entry = entries[index]
            if entry.name.range(of:term,options:options.union(.anchored)) != nil { return (0,index) }
            if entry.name.range(of:term,options:options) != nil { return (1,index) }
            if entry.page.range(of:term,options:options.union(.anchored)) != nil { return (2,index) }
            return nil
        }.sorted { ($0.0,$0.1) < ($1.0,$1.1) }.map(\.1)
    }

    private weak var room:NativeWorkspace?
    private let field = UISearchTextField()
    private let fade = SettingsFade()
    private var home:[NativeWorkspace.Row] = []
    /// The row to point out once its page has loaded.
    var spotlight:String?
    /// What is left of the month, once it has loaded.
    var usage:String?
    private(set) var shown = false

    init(_ room:NativeWorkspace) {
        self.room = room
        super.init()
        styleSearch(field,radius:25)
        field.placeholder = L10n.string("settings.next.search", table:.settings)
        field.font = .face(forTextStyle:.body)
        field.adjustsFontForContentSizeCategory = true
        field.returnKeyType = .search
        field.autocorrectionType = .no
        field.accessibilityIdentifier = "settings-search"
        field.delegate = self
        field.isHidden = true
        field.addAction(UIAction { [weak self] _ in self?.search() },for:.editingChanged)
        // The first page names the search engine.
        NotificationCenter.default.addObserver(self,selector:#selector(engineChanged),name:.browserChanged,object:nil)
    }

    @objc private func engineChanged() {
        guard let room, room.destination == .settings, room.settingsPage == "Settings" else { return }
        room.settingsHub()
    }

    /// Shows the field on the first page only, and returns the room it takes.
    func layout() -> CGFloat {
        guard let room else { return 0 }
        let show = room.destination == .settings && room.settingsPage == "Settings" && !room.botMode
        if show, field.superview == nil {
            room.view.install(fade)
            room.view.install(field)
            let width = field.widthAnchor.constraint(equalTo:room.table.widthAnchor,constant:-32)
            width.priority = .defaultHigh
            let rest = field.bottomAnchor.constraint(equalTo:room.view.safeAreaLayoutGuide.bottomAnchor,constant:-6)
            rest.priority = .defaultHigh
            NSLayoutConstraint.activate([
                fade.leadingAnchor.constraint(equalTo:room.table.leadingAnchor),
                fade.trailingAnchor.constraint(equalTo:room.table.trailingAnchor),
                fade.topAnchor.constraint(equalTo:field.topAnchor,constant:-34),
                fade.bottomAnchor.constraint(equalTo:room.view.bottomAnchor),
                width,rest,field.widthAnchor.constraint(lessThanOrEqualToConstant:560),
                field.centerXAnchor.constraint(equalTo:room.table.centerXAnchor),
                field.heightAnchor.constraint(equalToConstant:50),
                field.bottomAnchor.constraint(lessThanOrEqualTo:room.view.keyboardLayoutGuide.topAnchor,constant:-10)
            ])
        }
        if show != shown {
            shown = show
            field.isHidden = !show
            fade.isHidden = !show
            if !show { field.resignFirstResponder(); reset() }
        }
        return show ? 62 : 0
    }

    func reset() {
        guard field.text?.isEmpty == false || !home.isEmpty else { return }
        field.text = nil
        home = []
        room?.query = ""
    }

    /// The first page was built again. Keep the results if someone is searching.
    func rebuilt(_ rows:[NativeWorkspace.Row]) -> [NativeWorkspace.Row] {
        guard field.text?.isEmpty == false else { home = []; return rows }
        home = rows
        return results()
    }

    private func search() {
        guard let room else { return }
        if home.isEmpty { home = room.rows }
        let term = field.text ?? ""
        room.query = term
        room.rows = term.isEmpty ? home : results()
        if term.isEmpty { home = [] }
        room.table.reloadData()
        room.refreshEmptyState()
        room.table.setContentOffset(CGPoint(x:0,y:-room.table.adjustedContentInset.top),animated:false)
    }

    private func results() -> [NativeWorkspace.Row] {
        var entries:[(name:String,page:String)] = [], opens:[()->Void] = []
        for row in home {
            guard let action = row.action else { continue }
            entries.append((row.title,""))
            opens.append(action)
            guard let page = Self.index.first(where:{ Self.label($0.page) == row.title }) else { continue }
            for key in page.names {
                let name = Self.label(key)
                entries.append((name,row.title))
                opens.append { [weak self] in self?.spotlight = name; action() }
            }
        }
        return Self.matches(field.text ?? "",in:entries).map { index in
            NativeWorkspace.Row(title:entries[index].name,detail:entries[index].page,action:{ [weak self] in
                guard let self, let room else { return }
                field.resignFirstResponder()
                // Going back returns to the whole first page, not to an old search.
                room.rows = home
                reset()
                opens[index]()
            })
        }
    }

    func textFieldShouldReturn(_ field:UITextField) -> Bool { field.resignFirstResponder(); return true }

    /// Scrolls to the setting that was searched for and marks it once.
    func point() {
        guard let name = spotlight, let room, let row = room.rows.firstIndex(where:{ $0.title == name }) else { return }
        spotlight = nil
        let path = IndexPath(row:row,section:0)
        room.table.layoutIfNeeded()
        room.table.scrollToRow(at:path,at:.middle,animated:false)
        room.table.layoutIfNeeded()
        guard let cell = room.table.cellForRow(at:path) else { return }
        let slab = (cell as? SettingCell)?.surface ?? (cell as? SettingsBlock)?.slab ?? cell.contentView
        let mark = UIView()
        mark.isUserInteractionEnabled = false
        mark.backgroundColor = TideTheme.controlAccent.color.withAlphaComponent(0.2)
        mark.layer.cornerCurve = .continuous
        mark.layer.cornerRadius = slab.layer.cornerRadius
        mark.layer.maskedCorners = slab.layer.maskedCorners
        slab.install(mark)
        mark.pinEdges(to:slab)
        UIView.animate(withDuration:0.7,delay:0.7,options:.allowUserInteraction) { mark.alpha = 0 } completion: { _ in mark.removeFromSuperview() }
        UIAccessibility.post(notification:.layoutChanged,argument:cell)
    }
}

/// Lets rows dissolve into the page before they reach the search field.
private final class SettingsFade:UIView {
    override class var layerClass:AnyClass { CAGradientLayer.self }
    init() {
        super.init(frame:.zero)
        isUserInteractionEnabled = false
        isHidden = true
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view:SettingsFade,_:UITraitCollection) in view.paint() }
    }
    required init?(coder:NSCoder) { fatalError() }
    private func paint() {
        let page = TideTheme.paper.color.resolvedColor(with:traitCollection)
        let layer = layer as! CAGradientLayer
        layer.colors = [page.withAlphaComponent(0).cgColor,page.cgColor,page.cgColor]
        layer.locations = [0,0.3,1]
    }
}

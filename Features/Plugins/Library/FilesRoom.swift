import UIKit
import UniformTypeIdentifiers

enum FileListing {
    enum Scope: String, CaseIterable {
        case name, contents, type
        var title: String {
            switch self { case .name: "Name"; case .contents: "Contents"; case .type: "Type" }
        }
    }
    enum Order: String, CaseIterable {
        case name = "Name", type = "Type", size = "Size", modified = "Modified"
    }
    struct Item {
        let id: String, name: String, folder: Bool, size: Int64, mime: String
        let modified: Date?, parent: String?, hash: String?
        var path: String { "files/items/" + id }
        init?(_ data: Object) {
            guard let id = data["id"] as? String, let name = data["name"] as? String,
                  !id.isEmpty, !id.contains("/"), !name.isEmpty else { return nil }
            self.id = id
            self.name = name
            folder = data["kind"] as? String == "folder"
            parent = data["parentId"] as? String
            hash = data["contentHash"] as? String
            size = (data["size"] as? NSNumber)?.int64Value ?? 0
            mime = data["mediaType"] as? String ?? "application/octet-stream"
            let date = data["updatedAt"] as? String ?? ""
            modified = (try? Date(date, strategy: .iso8601.time(includingFractionalSeconds: true))) ??
                (try? Date(date, strategy: .iso8601))
        }
        var ext: String { (name as NSString).pathExtension }
        var kind: String { folder ? L10n.string("vault.files_room.folder", table: .vault) : ext.isEmpty ? mime : ext.uppercased() }
        var detail: String {
            let date = modified.map { value in
                Calendar.current.isDateInToday(value) ? value.formatted(date:.omitted,time:.shortened) :
                    value.formatted(date:.abbreviated,time:.omitted)
            }
            return [kind, FileListing.bytes(size), date].compactMap { $0 }.joined(separator:" · ")
        }
        var icon: (String, UIColor) {
            if folder { return ("folder.fill", .systemBlue) }
            let type = UTType(filenameExtension:ext) ?? UTType(mimeType:mime) ?? .data
            if type.conforms(to:.image) { return ("photo", .systemPink) }
            if type.conforms(to:.movie) { return ("film", .systemPurple) }
            if type.conforms(to:.audio) { return ("waveform", .systemIndigo) }
            if type.conforms(to:.pdf) { return ("doc.richtext", .systemRed) }
            if type.conforms(to:.archive) { return ("doc.zipper", .systemOrange) }
            if type.conforms(to:.spreadsheet) || type.conforms(to:.commaSeparatedText) { return ("tablecells", .systemGreen) }
            return ("doc.text", .systemBlue)
        }
    }

    static func bytes(_ count: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: count)
    }

    static func path(parent: String?, query: String, scope: Scope) -> String {
        var parts = URLComponents()
        parts.path = "files"
        var params = [URLQueryItem]()
        if let parent { params.append(.init(name:"parent", value:parent)) }
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        if !term.isEmpty {
            params.append(.init(name:"q", value:term))
            if scope != .name { params.append(.init(name:"in", value:scope.rawValue)) }
        }
        if !params.isEmpty { parts.queryItems = params }
        return (parts.string ?? "files").replacingOccurrences(of:"+",with:"%2B")
    }

    static func sorted(_ items:[Item], by order:Order, descending:Bool) -> [Item] {
        items.sorted { lhs,rhs in
            if lhs.folder != rhs.folder { return lhs.folder }
            let comparison: ComparisonResult
            switch order {
            case .name: comparison = lhs.name.localizedStandardCompare(rhs.name)
            case .type: comparison = lhs.kind.localizedStandardCompare(rhs.kind)
            case .size: comparison = NSNumber(value:lhs.size).compare(NSNumber(value:rhs.size))
            case .modified: comparison = (lhs.modified ?? .distantPast).compare(rhs.modified ?? .distantPast)
            }
            if comparison == .orderedSame { return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending }
            return comparison == (descending ? .orderedDescending : .orderedAscending)
        }
    }

    static func copyName(_ name:String, in names:[String]) -> String {
        let existing = Set(names.map { $0.lowercased() })
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var candidate = name
        var index = 2
        while existing.contains(candidate.lowercased()) {
            candidate = stem + " " + String(index) + (ext.isEmpty ? "" : "." + ext)
            index += 1
        }
        return candidate
    }
}

/// One browser per workspace. Preserve the active folder when searching the
/// whole account and keep search focus stable while results reload.
@MainActor final class FilesRoom: NSObject, UITextFieldDelegate {
    private weak var host: NativeWorkspace?
    private let search = UISearchTextField()
    private let scopeButton = PressFeedbackButton(type:.custom)
    private let sort = PressFeedbackButton(type:.custom)
    private let summary = label("", .meta, color:TideTheme.secondary)
    private let toolbar = UIStackView()
    private lazy var uploadButton = GlyphButton("square.and.arrow.up","Upload") { [weak self] in
        self?.host?.view.endEditing(true)
        self?.host?.media.documents()
    }
    private let progress = UIActivityIndicatorView(style:.medium)
    private var scope = FileListing.Scope.name
    private var order = FileListing.Order.name
    private var descending = false
    private var entries = [FileListing.Item]()
    private var crumbs = [Object]()
    private struct Location {
        let folder:String?, query:String, title:String?, status:String?
        let entries:[FileListing.Item], crumbs:[Object], space:Object
        let offset:CGPoint, scope:FileListing.Scope, order:FileListing.Order, descending:Bool
    }
    private var locations = [Location]()
    private func saveLocation(_ host:NativeWorkspace) {
        locations.append(Location(folder:host.folder,query:host.query,title:host.heading.text,status:host.status.text,
            entries:entries,crumbs:crumbs,space:space,offset:host.table.contentOffset,scope:scope,order:order,descending:descending))
        host.pageMotion.push(host.view)
    }
    private var space = Object()
    private var clipboard: (item: FileListing.Item, move: Bool)?
    private var debounce: Task<Void,Never>?
    private var sequence = UUID()
    private var transfers = [UUID: Task<Void,Never>]()
    private var uploadFailures = [String]()
    private var previewDirectory: URL?
    private var ready: Bool { space["ready"] as? Bool ?? true }
    private var isSearching: Bool { host?.query.isEmpty == false }

    init(_ host: NativeWorkspace) {
        self.host = host
        super.init()
        host.buttons([])
        host.heading.text = L10n.string("vault.files_room.files", table: .vault)
        styleSearch(search)
        search.attributedPlaceholder = NSAttributedString(string:L10n.string("vault.files_room.search_files", table: .vault),attributes:[.foregroundColor:TideTheme.secondary.color])
        search.accessibilityLabel = L10n.string("accessibility.files_room.search_files", table: .accessibility)
        search.accessibilityIdentifier = "files-search"
        search.autocorrectionType = .no
        search.autocapitalizationType = .none
        search.returnKeyType = .search
        search.delegate = self
        search.addTarget(self, action:#selector(searchChanged), for:.editingChanged)
        search.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
        search.setContentCompressionResistancePriority(.defaultLow, for:.horizontal)
        scopeButton.accessibilityIdentifier = "files-scope"
        sort.accessibilityIdentifier = "files-sort"
        let more = GlyphButton("ellipsis","File options") { [weak self] in self?.options() }
        more.accessibilityIdentifier = "files-options"
        uploadButton.accessibilityIdentifier = "room-Upload"
        let top = UIStackView(arrangedSubviews:[search, uploadButton, more])
        top.spacing = 8
        top.alignment = .center
        summary.textAlignment = .right
        summary.setContentHuggingPriority(.defaultLow, for:.horizontal)
        for b in [scopeButton,sort] {
            b.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
            b.setContentHuggingPriority(.defaultHigh,for:.horizontal)
            b.widthAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
        }
        summary.numberOfLines = 2
        summary.setContentCompressionResistancePriority(.defaultLow, for:.horizontal)
        summary.adjustsFontSizeToFitWidth = true
        summary.minimumScaleFactor = 0.86
        // Keep the progress slot stable while the indicator hides and shows.
        // The search controls must keep their hit areas through repeated queries.
        let activity = UIView()
        activity.install(progress)
        NSLayoutConstraint.activate([
            activity.widthAnchor.constraint(equalToConstant:20),
            activity.heightAnchor.constraint(equalTo:activity.widthAnchor),
            progress.centerXAnchor.constraint(equalTo:activity.centerXAnchor),
            progress.centerYAnchor.constraint(equalTo:activity.centerYAnchor)
        ])
        let meta = UIStackView(arrangedSubviews:[scopeButton, sort, activity, summary])
        meta.spacing = 4
        meta.alignment = .center
        meta.isLayoutMarginsRelativeArrangement = true
        meta.directionalLayoutMargins.trailing = 6
        toolbar.axis = .vertical
        toolbar.spacing = 2
        toolbar.addArrangedSubview(top)
        toolbar.addArrangedSubview(meta)
        host.actions.addArrangedSubview(toolbar)
        toolbar.widthAnchor.constraint(equalTo:host.header.widthAnchor).isActive = true
        updateControls()
    }

    func invalidate() {
        debounce?.cancel()
        transfers.values.forEach { $0.cancel() }
        if let previewDirectory { try? FileManager.default.removeItem(at:previewDirectory) }
        toolbar.removeFromSuperview()
        host = nil
    }

    private func updateControls() {
        func configure(_ button:UIButton, _ title:String, _ image:String, active:Bool) {
            var style = UIButton.Configuration.plain().typed
            style.title = L10n.string(title, table: .common)
            style.titleTextAttributesTransformer = .init { input in
                var changed = input
                changed.font = UIFontMetrics(forTextStyle:.subheadline).scaledFont(for:.face(ofSize:14, weight:.medium),maximumPointSize:19)
                return changed
            }
            style.image = UIImage(icon:image,withConfiguration:UIImage.SymbolConfiguration(pointSize:13, weight:.medium))
            style.baseForegroundColor = active ? TideTheme.controlAccent.color : TideTheme.reply.color
            style.imagePadding = 6
            style.contentInsets = .init(top:6,leading:7,bottom:6,trailing:7)
            button.configuration = style
            button.setContentCompressionResistancePriority(.defaultHigh, for:.horizontal)
        }
        configure(scopeButton,scope.title,"line.3.horizontal.decrease",active:scope != .name)
        configure(sort, order == .name ? "Sort" : order.rawValue, descending ? "arrow.down" : "arrow.up",active:order != .name || descending)
        scopes()
        orders()
        scopeButton.accessibilityLabel = L10n.string("accessibility.files_room.search_in", table: .accessibility) + ", " + L10n.string(scope.title, table: .common)
        sort.accessibilityLabel = L10n.string("accessibility.files_room.sort", table: .accessibility) + ", " + L10n.string(order.rawValue, table: .common) + ", " + L10n.string(descending ? "Descending":"Ascending", table: .common)
        summary.accessibilityLabel = nil
        if !transfers.isEmpty {
            summary.text = L10n.string("vault.files_room.uploading", table: .vault) + " " + String(transfers.count)
        } else if let used = space["usedBytes"] as? NSNumber, let quota = space["quotaBytes"] as? NSNumber {
            summary.text = FileListing.bytes(used.int64Value) + " / " + FileListing.bytes(quota.int64Value)
            summary.accessibilityLabel = L10n.string("accessibility.files_room.storage", table: .accessibility) + ", " + (summary.text ?? "")
        } else { summary.text = nil }
        uploadButton.isEnabled = ready
        search.isEnabled = ready
        scopeButton.isEnabled = ready
        sort.isEnabled = ready
    }

    func textFieldShouldReturn(_ textField:UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    @objc private func searchChanged() {
        guard let host, search.markedTextRange == nil else { return }
        debounce?.cancel()
        let value = (search.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        if !isSearching && !value.isEmpty { saveLocation(host) }
        if isSearching && value.isEmpty { host.pageMotion.pop(host.view) { [weak self] in self?.back() }; return }
        host.query = value
        sequence = UUID()
        if host.query.isEmpty { host.reloadRoom(); return }
        debounce = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(235)) } catch { return }
            self?.host?.reloadRoom()
        }
    }

    private func choiceMenu(_ title:String,_ items:[PaletteItem]) -> UIMenu {
        UIMenu(title:L10n.string(title, table: .common),children:items.map { item in
            let selected = item.icon == "checkmark.circle.fill"
            let icon = selected || item.icon == "circle" ? nil : UIImage(icon:item.icon)
            return UIAction(title:item.title,image:icon,state:selected ? .on : .off) { _ in item.perform() }
        })
    }

    private func scopes() {
        let items = FileListing.Scope.allCases.map { mode in
            PaletteItem(mode.title,icon:mode == scope ? "checkmark.circle.fill" : "circle") { [weak self] in
                guard let self else { return }
                scope = mode
                updateControls()
                if isSearching { host?.reloadRoom() }
                search.becomeFirstResponder()
            }
        }
        let menu = choiceMenu("Search in",items); scopeButton.unfold { menu }
    }

    private func orders() {
        var items = FileListing.Order.allCases.map { key in
            PaletteItem(key.rawValue,icon:key == order ? "checkmark.circle.fill" : "circle") { [weak self] in
                guard let self else { return }
                descending = order == key ? !descending : key == .modified || key == .size
                order = key
                render()
            }
        }
        items.append(PaletteItem(descending ? "Ascending":"Descending",icon:descending ? "arrow.up":"arrow.down") { [weak self] in
            self?.descending.toggle()
            self?.render()
        })
        let menu = choiceMenu("Sort",items); sort.unfold { menu }
    }

    private func show(_ title:String, _ items:[PaletteItem], from anchor:UIView? = nil) {
        guard let host else { return }
        let palette = ActionPalette(title,items:items)
        palette.source = anchor
        palette.show(in:host)
    }

    func load() async throws {
        guard let host else { return }
        let ticket = UUID()
        sequence = ticket
        progress.startAnimating()
        defer { if ticket == sequence { progress.stopAnimating() } }
        let path = FileListing.path(parent:host.folder,query:host.query,scope:scope)
        let data: Object
        do { data = try await host.api.json(path) }
        catch {
            guard sequence == ticket else { return }
            throw error
        }
        try Task.checkCancellation()
        guard self.host === host, sequence == ticket else { return }
        space = data
        if !isSearching { crumbs = data["crumbs"] as? [Object] ?? [] }
        let title = crumbs.last?["name"] as? String
        host.heading.text = isSearching ? L10n.string("vault.files_room.search_files", table: .vault) : host.folder == nil ? L10n.string("vault.files_room.files", table: .vault) : title ?? L10n.string("vault.files_room.files", table: .vault)
        entries = (data["items"] as? [Object] ?? []).compactMap(FileListing.Item.init)
        host.status.text = (data["notice"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if !uploadFailures.isEmpty {
            host.status.text = uploadFailures.joined(separator:"\n")
            uploadFailures = []
        } else if let clipboard {
            host.status.text = L10n.string(clipboard.move ? "Choose a folder, then Move here in File options." : "Choose Paste in File options.", table: .common)
        }
        render()
    }

    private func render() {
        guard let host else { return }
        entries = FileListing.sorted(entries,by:order,descending:descending)
        host.rows = entries.map { item in
            NativeWorkspace.Row(title:item.name,detail:item.detail,action:{ [weak self] in
                if item.folder { self?.open(item.id) }
                else { self?.download(item,share:false) }
            },menu:commands(for:item))
        }
        updateControls()
        host.table.reloadData()
        host.table.setContentOffset(.init(x:0,y:-host.table.adjustedContentInset.top),animated:false)
    }

    func cell(at index:IndexPath) -> UITableViewCell? {
        guard let host, entries.indices.contains(index.row) else { return nil }
        let item = entries[index.row]
        let cell = host.table.dequeueReusableCell(withIdentifier:"cloud-file") ??
            UITableViewCell(style:.subtitle,reuseIdentifier:"cloud-file")
        var content = cell.defaultContentConfiguration()
        content.text = item.name
        content.textProperties.font = .face(forTextStyle:.body)
        content.textProperties.numberOfLines = 2
        content.textProperties.lineBreakMode = .byTruncatingMiddle
        content.textProperties.color = TideTheme.ink.color
        content.secondaryText = item.detail
        content.secondaryTextProperties.font = .face(forTextStyle:.footnote)
        content.secondaryTextProperties.color = TideTheme.secondary.color
        content.secondaryTextProperties.numberOfLines = 2
        content.textToSecondaryTextVerticalPadding = 4
        content.directionalLayoutMargins = .init(top:12,leading:20,bottom:12,trailing:4)
        let (symbol,tint) = item.icon
        content.image = UIImage(icon:symbol,withConfiguration:UIImage.SymbolConfiguration(pointSize:25,weight:.regular))
        content.imageProperties.tintColor = tint
        content.imageProperties.reservedLayoutSize = CGSize(width:32,height:32)
        content.imageToTextPadding = 12
        cell.contentConfiguration = content
        cell.backgroundColor = .clear
        let items = host.rows[index.row].menu ?? []
        let more = PressFeedbackButton(type:.custom)
        more.frame.size = CGSize(width:44,height:44)
        more.tintColor = TideTheme.secondary.color
        more.setImage(UIImage(icon:"ellipsis"),for:.normal)
        more.accessibilityLabel = L10n.string("accessibility.files_room.file_options", table: .accessibility) + ", " + item.name
        more.accessibilityIdentifier = "file-menu-" + item.name
        more.addAction(UIAction { [weak self, weak more] _ in self?.show(item.name,items,from:more) },for:.touchUpInside)
        cell.accessoryView = more
        cell.accessibilityCustomActions = items.map { item in
            UIAccessibilityCustomAction(name:item.title) { _ in item.perform(); return true }
        }
        return cell
    }

    var canGoBack: Bool { !locations.isEmpty || isSearching || host?.folder != nil }

    func back() {
        guard let host else { return }
        guard let previous = locations.popLast() else {
            open(isSearching ? host.folder : crumbs.dropLast().last?["id"] as? String,save:false)
            return
        }
        debounce?.cancel()
        sequence = UUID()
        progress.stopAnimating()
        search.resignFirstResponder()
        search.text = previous.query
        host.folder = previous.folder
        host.query = previous.query
        host.heading.text = previous.title
        host.status.text = previous.status
        entries = previous.entries
        crumbs = previous.crumbs
        space = previous.space
        scope = previous.scope
        order = previous.order
        descending = previous.descending
        render()
        host.table.layoutIfNeeded()
        host.table.contentOffset = previous.offset
        host.refreshEmptyState()
    }

    private func open(_ folder:String?,save:Bool = true) {
        guard let host else { return }
        if save { saveLocation(host) }
        debounce?.cancel()
        search.resignFirstResponder()
        search.text = ""
        host.query = ""
        host.folder = folder
        host.media.invalidatePending()
        uploadFailures = []
        entries = []
        host.rows = []
        host.table.reloadData()
        host.reloadRoom()
    }

    private func options() {
        guard let host else { return }
        var items = [PaletteItem]()
        if ready && !isSearching {
            items.append(PaletteItem("New folder",icon:"folder.badge.plus") { [weak self] in self?.nameItem(nil) })
            if let clipboard {
                items.append(PaletteItem(clipboard.move ? "Move here":"Paste",icon:"doc.on.clipboard") { [weak self] in self?.paste() })
                items.append(PaletteItem("Cancel transfer",icon:"xmark.circle") { [weak self] in self?.clipboard = nil })
            }
        }
        if canGoBack {
            items.append(PaletteItem("Parent folder",icon:"arrow.up") { [weak self] in self?.host?.popPage() })
            if crumbs.count > 2 {
                items.append(PaletteItem("Folders",icon:"folder") { [weak self] in
                    guard let self else { return }
                    let paths = crumbs.dropLast().map { crumb in
                        PaletteItem(crumb["name"] as? String ?? L10n.string("vault.files_room.files", table: .vault),icon:"folder") { [weak self] in self?.open(crumb["id"] as? String) }
                    }
                    show("Folders",paths)
                })
            }
        }
        items.append(PaletteItem("Refresh",icon:"arrow.clockwise") { [weak host] in host?.reloadRoom() })
        if space["scope"] as? String == "tenant",let providers = space["providers"] as? [Object],!providers.isEmpty {
            items.append(PaletteItem("Storage connection",icon:"externaldrive") { [weak self] in
                self?.host?.configureStorage(providers,saved:self?.space["saved"] as? [String:String] ?? [:])
            })
            if ready, !(space["provider"] as? String ?? "").isEmpty {
                items.append(PaletteItem("Disconnect",icon:"externaldrive.badge.minus",destructive:true) { [weak host] in
                    host?.confirm(L10n.string("vault.files_room.disconnect_storage", table: .vault)) { [weak host] in host?.mutate("files/store","DELETE",nil) }
                })
            }
        }
        show("File options",items)
    }

    private func commands(for item:FileListing.Item) -> [PaletteItem] {
        var items = [PaletteItem("Rename",icon:"pencil") { [weak self] in self?.nameItem(item) }]
        if !item.folder {
            items.append(PaletteItem("Share",icon:"square.and.arrow.up") { [weak self] in self?.download(item,share:true) })
            items.append(PaletteItem("Copy",icon:"doc.on.doc") { [weak self] in self?.startTransfer(item,move:false) })
        }
        items.append(PaletteItem("Move",icon:"folder") { [weak self] in self?.startTransfer(item,move:true) })
        items.append(PaletteItem("Delete",icon:"trash",destructive:true) { [weak self] in
            guard let host = self?.host else { return }
            let confirm = ActionPalette(item.folder ? "Delete folder and contents?" : "Delete file?",detail:item.name)
            confirm.show(in:host,submit:"Delete",destructive:true) { [weak self] _ in
                if self?.clipboard?.item.id == item.id { self?.clipboard = nil }
                self?.host?.mutate(item.path,"DELETE",nil)
            }
        })
        return items
    }

    private func nameItem(_ item:FileListing.Item?) {
        guard let host else { return }
        let form = ActionPalette(item == nil ? "New folder":"Rename")
        let field = form.field("Name",value:item?.name ?? "")
        field.accessibilityIdentifier = "file-name"
        form.canSubmit = { values in
            let name = values[0].trimmingCharacters(in:.whitespacesAndNewlines)
            return !["",".",".."].contains(name) && name.utf16.count <= 240 && !name.contains("/") && !name.contains("\\")
        }
        form.show(in:host,submit:"Done") { [weak host] values in
            guard let host else { return }
            let name = values[0].trimmingCharacters(in:.whitespacesAndNewlines)
            if let item { host.mutate(item.path,"PATCH",["name":name]) }
            else { host.mutate("files/folders","POST",["name":name,"parentId":host.folder as Any? ?? NSNull()]) }
        }
    }

    private func startTransfer(_ item:FileListing.Item,move:Bool) {
        clipboard = (item,move)
        host?.status.text = L10n.string(move ? "Choose a folder, then Move here in File options." : "Choose Paste in File options.", table: .common)
        TouchFeedback.shared.play(.copy)
    }

    private func paste() {
        guard let host, let clipboard else { return }
        let source = clipboard.item
        let parent = host.folder
        let name = FileListing.copyName(source.name, in:entries.map(\.name))
        host.run { [weak self] in
            let destination: Object = ["parentId":parent as Any? ?? NSNull()]
            if clipboard.move {
                _ = try await host.api.json(source.path,"PATCH",destination)
            } else if let hash = source.hash, !hash.isEmpty {
                var body = destination
                body["hash"] = hash; body["name"] = name
                body["origin"] = "upload"; body["mediaType"] = source.mime
                _ = try await host.api.json("files/items/link","POST",body)
            } else {
                let bytes = try await host.api.checked(host.api.request(source.path))
                try Task.checkCancellation()
                try await host.api.upload(DraftFile(name:name,mime:source.mime,bytes:bytes),parent:parent)
            }
            try Task.checkCancellation()
            self?.clipboard = nil
            try await host.loadRoom()
        }
    }

    private func download(_ item:FileListing.Item,share:Bool) {
        guard let host else { return }
        host.view.endEditing(true)
        host.run { [weak self] in
            let bytes = try await host.api.checked(host.api.request(item.path))
            try Task.checkCancellation()
            guard let self, self.host === host else { return }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
            let filename = (item.name as NSString).lastPathComponent
            guard !["", ".", "..", "/"].contains(filename) else { throw CocoaError(.fileWriteInvalidFileName) }
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            let url = directory.appendingPathComponent(filename)
            try bytes.write(to:url,options:[.atomic,.completeFileProtection])
            if let previewDirectory { try? FileManager.default.removeItem(at:previewDirectory) }
            previewDirectory = directory
            if share { host.share([url]) } else { host.preview(url) }
        }
    }

    func upload(_ file:DraftFile) {
        guard let host else { return }
        let key = UUID(), parent = host.folder
        if transfers.isEmpty { uploadFailures = [] }
        transfers[key] = Task { [weak self] in
            do {
                try await host.api.upload(file,parent:parent)
                try Task.checkCancellation()
                TouchFeedback.shared.play(.success)
            } catch {
                if !Task.isCancelled { self?.uploadFailures.append(file.name + " · " + NativeWorkspace.readableError(error)) }
            }
            guard let self, self.host === host else { return }
            transfers[key] = nil
            updateControls()
            if transfers.isEmpty { host.reloadRoom() }
        }
        updateControls()
    }
}

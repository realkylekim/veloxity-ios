import UIKit
import Photos
import PhotosUI
import UniformTypeIdentifiers


/// Lay out original aspect ratios without querying Photos during scroll.
private final class WorkGrid: UICollectionViewLayout {
    var sizes: [CGSize] = [] { didSet { invalidateLayout() } }
    private var frames = [UICollectionViewLayoutAttributes]()
    private var extent = CGSize.zero
    override var collectionViewContentSize: CGSize { extent }

    override func prepare() {
        guard let collectionView, collectionView.bounds.width > 0 else { return }
        let width = collectionView.bounds.width
        let columns = max(2, Int(width / 220))
        let itemWidth = (width - 32 - 10 * CGFloat(columns - 1)) / CGFloat(columns)
        var bottom = Array(repeating: CGFloat.zero, count: columns)
        frames = sizes.enumerated().map { index, size in
            let column = bottom.indices.min { bottom[$0] < bottom[$1] } ?? 0
            let ratio = min(1.65, max(0.52, size.height / max(size.width, 1)))
            let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
            attributes.frame = CGRect(x: 16 + CGFloat(column) * (itemWidth + 10), y: bottom[column],
                                      width: itemWidth, height: itemWidth * ratio).integral
            bottom[column] = attributes.frame.maxY + 10
            return attributes
        }
        extent = CGSize(width: width, height: bottom.max() ?? 0)
    }

    override func shouldInvalidateLayout(forBoundsChange bounds: CGRect) -> Bool {
        bounds.width != collectionView?.bounds.width
    }
    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        frames.filter { rect.intersects($0.frame) }
    }
    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
        frames.indices.contains(path.item) ? frames[path.item] : nil
    }
}

private final class WorkCell: UICollectionViewCell {
    private let photo = UIImageView()
    private let mark = UIImageView()
    private var request = PHInvalidImageRequestID
    private var identifier: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        contentView.layer.cornerRadius = 22
        contentView.layer.cornerCurve = .continuous
        contentView.clipsToBounds = true
        contentView.backgroundColor = UIColor(white: 0.22, alpha: 1)
        photo.contentMode = .scaleAspectFill
        photo.tintColor = .lightGray
        mark.tintColor = .white
        mark.backgroundColor = UIColor.black.withAlphaComponent(0.54)
        mark.layer.cornerRadius = 13
        contentView.addSubview(photo)
        contentView.addSubview(mark)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        photo.frame = contentView.bounds
        mark.frame = CGRect(x: bounds.width - 36, y: 10, width: 26, height: 26)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        identifier = nil
        photo.image = nil
        PHImageManager.default().cancelImageRequest(request)
    }

    override var isHighlighted: Bool {
        didSet { contentView.alpha = isHighlighted ? 0.74 : 1 }
    }

    func updateSelection(_ selecting: Bool, checked: Bool) {
        mark.isHidden = !selecting
        mark.image = UIImage(systemName: checked ? "checkmark.circle.fill" : "circle")
        photo.alpha = checked ? 0.65 : 1
        accessibilityTraits = checked ? [.image, .button, .selected] : [.image, .button]
    }

    func load(_ asset: PHAsset, index: Int) {
        identifier = asset.localIdentifier
        accessibilityIdentifier = "depth.album.work.\(index)"
        accessibilityLabel = [L10n.string("accessibility.depth_album.work", table: .accessibility) + " \(index + 1)", asset.creationDate?.formatted()].compactMap { $0 }.joined(separator: ", ")
        let scale = traitCollection.displayScale
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.resizeMode = .fast
        request = PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { [weak self] image, _ in
            guard self?.identifier == asset.localIdentifier else { return }
            self?.photo.contentMode = image == nil ? .center : .scaleAspectFill
            self?.photo.image = image ?? UIImage(systemName: "icloud.slash")
        }
    }
}

final class DepthAlbumController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, PHPickerViewControllerDelegate {
    private static let key = "depth.savedPhotoIdentifiers"
    private static var identifiers: [String] {
        get { UserDefaults.standard.stringArray(forKey: key) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    static func record(_ identifier: String) {
        guard !identifier.isEmpty else { return }
        identifiers = [identifier] + identifiers.filter { $0 != identifier }
    }

    private let layout = WorkGrid()
    private lazy var gallery = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private let backdrop = CAGradientLayer(), fade = CAGradientLayer()
    private let header = UILabel(), heading = UILabel(), count = UILabel(), hint = UILabel()
    private let toolbar = UIVisualEffectView(effect:glassMaterial())
    private let footer = UIVisualEffectView(effect:glassMaterial())
    private let empty = UIStackView()
    private let emptyTitle = UILabel()
    private let emptyIcon = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let select = UIButton(type: .system), more = UIButton(type: .system), back = UIButton(type: .system)
    private let add = UIButton(type: .system), share = UIButton(type: .system), remove = UIButton(type: .system)
    private let sort = UIButton(type: .system), access = UIButton(type: .system)
    private var assets = [PHAsset]()
    private var selecting = false, newest = true, prompting = false
    private var selection = Set<String>()
    private var busy = false {
        didSet {
            if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
            for item in [gallery, toolbar, footer, sort, add, access] { item.isUserInteractionEnabled = !busy }
        }
    }
    private var status: PHAuthorizationStatus { PHPhotoLibrary.authorizationStatus(for: .readWrite) }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        backdrop.colors = [0.105, 0.062, 0.025, 0.055].map { UIColor(white: $0, alpha: 1).cgColor }
        backdrop.locations = [0, 0.22, 0.62, 1]
        view.layer.addSublayer(backdrop)
        gallery.backgroundColor = .clear
        gallery.contentInsetAdjustmentBehavior = .never
        gallery.dataSource = self
        gallery.delegate = self
        gallery.register(WorkCell.self, forCellWithReuseIdentifier: "work")
        view.addSubview(gallery)
        fade.colors = [UIColor.clear.cgColor, UIColor(white: 0.1, alpha: 0.96).cgColor]
        view.layer.addSublayer(fade)
        for item in [back, toolbar, header, heading, count, sort, empty, add, footer, spinner] { view.addSubview(item) }
        toolbar.contentView.addSubview(select)
        toolbar.contentView.addSubview(more)
        footer.contentView.addSubview(share)
        footer.contentView.addSubview(remove)
        for group in [toolbar,footer] {
            group.clipsToBounds = true
            group.layer.cornerCurve = .continuous
            group.layer.cornerRadius = 22
            if #available(iOS 26,*) { group.cornerConfiguration = .uniformCorners(radius:22) }
            if group.effect == nil { group.backgroundColor = .secondarySystemBackground }
        }
        // Resolve authorization and the saved set before revealing contextual actions.
        for element in [toolbar,footer,empty,sort,heading,count,access,add] { element.isHidden = true }
        header.text = L10n.string("vault.depth_album.album", table: .vault)
        heading.text = L10n.string("vault.depth_album.all_works", table: .vault)
        for item in [header, heading] {
            item.font = .systemFont(ofSize: 17, weight: .semibold)
            item.accessibilityTraits = .header
        }
        header.textAlignment = .center
        count.font = .systemFont(ofSize: 13)
        count.textColor = .lightGray
        count.adjustsFontSizeToFitWidth = true
        count.minimumScaleFactor = 0.8
        empty.axis = .vertical
        empty.alignment = .center
        empty.spacing = 10
        emptyIcon.preferredSymbolConfiguration = .init(pointSize:38,weight:.light)
        emptyIcon.tintColor = .secondaryLabel
        emptyTitle.font = .preferredFont(forTextStyle:.title2)
        emptyTitle.adjustsFontForContentSizeCategory = true
        emptyTitle.numberOfLines = 0
        emptyTitle.textAlignment = .center
        empty.addArrangedSubview(emptyIcon)
        empty.addArrangedSubview(emptyTitle)
        empty.setCustomSpacing(18,after:emptyIcon)
        empty.addArrangedSubview(hint)
        empty.addArrangedSubview(access)
        hint.numberOfLines = 0
        hint.textAlignment = .center
        hint.textColor = .secondaryLabel
        hint.font = .preferredFont(forTextStyle: .subheadline)
        hint.adjustsFontForContentSizeCategory = true
        access.heightAnchor.constraint(equalToConstant: 44).isActive = true
        access.widthAnchor.constraint(equalToConstant: 200).isActive = true

        configure(back, "back", L10n.string("vault.depth_album.back", table: .vault), icon: "chevron.left") { $0.dismiss(animated: true) }
        configure(more, "more", L10n.string("vault.library.more", table: .vault), icon: "ellipsis")
        configure(select, "select", L10n.string("vault.depth_album.select", table: .vault)) { $0.toggleSelection() }
        configure(add, "add", L10n.string("vault.depth_album.new_work", table: .vault), icon: "plus") { $0.pick() }
        configure(share, "share", L10n.string("vault.depth_album.share", table: .vault), icon: "square.and.arrow.up") { $0.shareSelected() }
        configure(remove, "remove", L10n.string("vault.library.remove", table: .vault), icon: "minus.circle") { $0.confirmRemoval() }
        configure(sort, "sort", L10n.string("vault.depth_album.newest_first", table: .vault))
        sort.setImage(UIImage(systemName: "arrow.up.arrow.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12)), for: .normal)
        sort.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        sort.layer.cornerRadius = 16
        sort.showsMenuAsPrimaryAction = true
        more.showsMenuAsPrimaryAction = true
        configure(access, "access", L10n.string("vault.depth_album.open_settings", table: .vault)) { $0.manageAccess() }
        add.setPreferredSymbolConfiguration(.init(pointSize: 26, weight: .medium), forImageIn: .normal)
        for button in [add,back,sort,access] {
            if #available(iOS 26,*), !UIAccessibility.isReduceTransparencyEnabled {
                var config = button === add ? UIButton.Configuration.prominentGlass() : .glass()
                config.cornerStyle = .capsule
                config.image = button.image(for:.normal)
                config.title = button.title(for:.normal)
                config.baseForegroundColor = button === add ? .black : .white
                if button === add { config.baseBackgroundColor = .white }
                config.imagePadding = 6
                config.contentInsets = .init(top:0,leading:4,bottom:0,trailing:4)
                if button === sort {
                    config.titleTextAttributesTransformer = .init { incoming in
                        var text = incoming
                        text.font = .systemFont(ofSize:13,weight:.medium)
                        return text
                    }
                }
                button.configuration = config
            } else {
                button.backgroundColor = button === add ? .white : .secondarySystemBackground
                button.layer.cornerRadius = button === add ? 30 : 22
                if button === add { button.tintColor = .black }
            }
        }
        remove.tintColor = .systemRed
        spinner.startAnimating()
        NotificationCenter.default.addObserver(self, selector: #selector(activated), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    private func configure(_ button: UIButton, _ id: String, _ title: String, icon: String? = nil,
                           action: ((DepthAlbumController) -> Void)? = nil) {
        button.accessibilityIdentifier = "depth.album." + id
        button.tintColor = .white
        button.titleLabel?.font = .systemFont(ofSize: 17, weight: .medium)
        if let icon {
            button.accessibilityLabel = title
            button.setImage(UIImage(systemName: icon), for: .normal)
        } else { button.setTitle(title, for: .normal) }
        if let action {
            button.addAction(UIAction { [weak self] _ in if let self { action(self) } }, for: .touchUpInside)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let y = safe.minY + 6, bottom = safe.maxY - 12
        let inset = max(0, (safe.width - 1120) / 2)
        let area = safe.insetBy(dx: inset, dy: 0)
        backdrop.frame = bounds
        back.frame = CGRect(x: area.minX + 16, y: y, width: 44, height: 44)
        let compact = area.width < 370
        let groupWidth:CGFloat = select.isHidden ? 44 : compact ? 106 : 126
        toolbar.frame = CGRect(x:area.maxX-16-groupWidth,y:y,width:groupWidth,height:44)
        select.frame = CGRect(x: 2, y: 0, width: max(0,toolbar.bounds.width - 46), height: 44)
        more.frame = CGRect(x: toolbar.bounds.width - 44, y: 0, width: 44, height: 44)
        header.frame = CGRect(x: min(area.midX - 33, toolbar.frame.minX - 72), y: y, width: 66, height: 44)
        heading.sizeToFit()
        heading.frame.origin = CGPoint(x: area.minX + 20, y: y + 84 - heading.bounds.midY)
        sort.frame = CGRect(x: area.maxX - 138, y: y + 62, width: 118, height: 44)
        count.frame = CGRect(x: heading.frame.maxX + 8, y: y + 70, width: max(0, sort.frame.minX - heading.frame.maxX - 12), height: 30)
        gallery.frame = CGRect(x: area.minX, y: y + 114, width: area.width, height: max(0, bounds.height - y - 114))
        gallery.contentInset.bottom = bounds.height - bottom + 94
        fade.frame = CGRect(x: 0, y: bottom - 110, width: bounds.width, height: bounds.height - bottom + 110)
        add.frame = CGRect(x: area.midX - 30, y: bottom - 60, width: 60, height: 60)
        footer.frame = CGRect(x: area.midX - 66, y: bottom - 55, width: 132, height: 44)
        share.frame = CGRect(x: 0, y: 0, width: 66, height: 44)
        remove.frame = CGRect(x: 66, y: 0, width: 66, height: 44)
        let width = min(area.width - 46, 330)
        empty.bounds.size = empty.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        empty.center = CGPoint(x: area.midX, y: (gallery.frame.minY + add.frame.minY) / 2)
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if spinner.isAnimating && !busy { refresh() }
    }
    override func viewWillAppear(_ animated:Bool) {
        super.viewWillAppear(animated)
        if status != .notDetermined || Self.identifiers.isEmpty { refresh() }
    }

    @objc private func activated() {
        if view.window != nil, presentedViewController == nil { refresh() }
    }

    private func refresh() {
        guard !prompting else { return }
        let ids = Self.identifiers
        if !ids.isEmpty, status == .notDetermined, !prompting {
            prompting = true
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.prompting = false
                    self?.refresh()
                }
            }
            return
        }
        var byID = [String: PHAsset]()
        let allowed = status == .authorized || status == .limited
        if allowed && !ids.isEmpty {
            PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
                byID[asset.localIdentifier] = asset
            }
        }
        assets = ids.compactMap { byID[$0] }
        if !newest { assets.reverse() }
        selection.formIntersection(byID.keys)
        if assets.isEmpty { selecting = false }
        layout.sizes = assets.map { CGSize(width: $0.pixelWidth, height: $0.pixelHeight) }
        gallery.reloadData()
        if !busy { spinner.stopAnimating() }
        empty.isHidden = !assets.isEmpty
        let needsAccess = !ids.isEmpty && !allowed
        emptyIcon.image = UIImage(systemName:needsAccess ? "photo.badge.exclamationmark" : "photo.on.rectangle.angled")
        emptyTitle.text = needsAccess ? L10n.string("vault.depth_album.photos_access", table: .vault) : L10n.string("vault.depth_album.no_works_yet", table: .vault)
        access.isHidden = ids.isEmpty || status == .authorized || status == .restricted
        access.setTitle(status == .limited ? L10n.string("vault.depth_album.choose_photos", table: .vault) : L10n.string("vault.depth_album.open_settings", table: .vault), for: .normal)
        if ids.isEmpty {
            hint.text = L10n.string("vault.depth_album.your_saved_depth_works_will", table: .vault)
        } else if !allowed {
            hint.text = L10n.string("vault.depth_album.photos_access_is_off_allow", table: .vault)
        } else if status == .limited {
            hint.text = L10n.string("vault.depth_album.choose_your_saved_works_in", table: .vault)
        } else {
            hint.text = L10n.string("vault.depth_album.your_saved_works_are_no", table: .vault)
        }
        updateControls()
        view.setNeedsLayout()
    }

    private func updateControls() {
        toolbar.isHidden = false
        select.isHidden = assets.isEmpty
        heading.isHidden = assets.isEmpty
        count.isHidden = assets.isEmpty
        sort.isHidden = assets.isEmpty
        let number = selecting ? selection.count : assets.count
        count.text = selecting
            ? L10n.format("vault.depth.selected_count", table: .vault, number)
            : L10n.format("vault.depth.works_count", table: .vault, number)
        select.setTitle(selecting ? L10n.string("vault.depth_album.done", table: .vault) : L10n.string("vault.depth_album.select", table: .vault), for: .normal)
        select.isEnabled = !assets.isEmpty
        add.isHidden = selecting
        footer.isHidden = !selecting
        share.isEnabled = !selection.isEmpty
        remove.isEnabled = !selection.isEmpty
        let order = [L10n.string("vault.depth_album.newest_first", table: .vault), L10n.string("vault.depth_album.oldest_first", table: .vault)]
        sort.setTitle(order[newest ? 0 : 1], for: .normal)
        sort.accessibilityLabel = order[newest ? 0 : 1]
        sort.menu = UIMenu(children: order.enumerated().map { index, name in
            UIAction(title: name, state: (index == 0) == newest ? .on : .off) { [weak self] _ in
                self?.newest = index == 0
                self?.refresh()
                self?.gallery.setContentOffset(.zero, animated: false)
            }
        })
        var actions = [UIAction(title: L10n.string("vault.depth_album.refresh", table: .vault), image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.refresh() }]
        if !assets.isEmpty {
            let all = selection.count == assets.count
            actions.append(UIAction(title: all ? L10n.string("vault.depth_album.deselect_all", table: .vault) : L10n.string("vault.depth_album.select_all", table: .vault),
                                    image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
                guard let self else { return }
                selecting = true
                selection = all ? [] : Set(assets.map(\.localIdentifier))
                updateControls()
            })
        }
        if status == .limited || status == .denied {
            actions.append(UIAction(title: L10n.string("vault.depth_album.manage_photos_access", table: .vault), image: UIImage(systemName: "photo")) { [weak self] _ in self?.manageAccess() })
        }
        more.menu = UIMenu(children: actions)
        for path in gallery.indexPathsForVisibleItems where assets.indices.contains(path.item) {
            (gallery.cellForItem(at: path) as? WorkCell)?.updateSelection(selecting, checked: selection.contains(assets[path.item].localIdentifier))
        }
    }

    private func manageAccess() {
        if status == .limited {
            PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: self) { [weak self] _ in
                DispatchQueue.main.async { self?.refresh() }
            }
        } else if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    private func toggleSelection() {
        selecting.toggle()
        selection.removeAll()
        updateControls()
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { assets.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "work", for: path) as! WorkCell
        let asset = assets[path.item]
        cell.load(asset, index: path.item)
        cell.updateSelection(selecting, checked: selection.contains(asset.localIdentifier))
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt path: IndexPath) {
        collectionView.deselectItem(at: path, animated: false)
        let asset = assets[path.item]
        if selecting {
            let key = asset.localIdentifier
            if !selection.insert(key).inserted { selection.remove(key) }
            updateControls()
            return
        }
        busy = true
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        PHImageManager.default().requestImage(for: asset, targetSize: PHImageManagerMaximumSize, contentMode: .aspectFit, options: options) { [weak self] image, _ in
            DispatchQueue.main.async { self?.edit(image) }
        }
    }

    private func confirmRemoval() {
        let chosen = selection
        let title = L10n.string("vault.depth_album.remove_from_album", table: .vault)
        let dialog = UIAlertController(title: title, message: L10n.string("vault.depth_album.the_originals_will_stay_in", table: .vault), preferredStyle: .alert)
        dialog.addAction(UIAlertAction(title: L10n.string("vault.local_vault.cancel", table: .vault), style: .cancel))
        dialog.addAction(UIAlertAction(title: title, style: .destructive) { [weak self] _ in
            Self.identifiers = Self.identifiers.filter { !chosen.contains($0) }
            self?.selecting = false
            self?.refresh()
        })
        present(dialog, animated: true)
    }

    private func pick() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true) { [weak self] in
            guard let provider = results.first?.itemProvider else { return }
            self?.busy = true
            provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
                DispatchQueue.main.async { self?.edit(object as? UIImage) }
            }
        }
    }

    private func edit(_ image: UIImage?) {
        busy = false
        guard view.window != nil else { return }
        guard let image else { failed(); return }
        let editor = DepthEditorController(image: image)
        editor.modalPresentationStyle = .fullScreen
        editor.onSave = { identifier in Self.record(identifier) }
        present(editor, animated: true)
    }

    private func failed() {
        busy = false
        let alert = UIAlertController(title: L10n.string("vault.depth_album.couldn_t_load_photo", table: .vault), message: L10n.string("vault.depth_album.check_your_connection_and_photos", table: .vault), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.string("vault.depth_album.ok", table: .vault), style: .default))
        present(alert, animated: true)
    }

    /// Export sequentially to avoid holding a selection of decoded images in memory.
    private func shareSelected() {
        let works = assets.filter { selection.contains($0.localIdentifier) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        catch { failed(); return }
        busy = true
        export(works[...], to: folder, urls: [])
    }

    private func export(_ works: ArraySlice<PHAsset>, to folder: URL, urls: [URL]) {
        guard let asset = works.first else {
            busy = false
            let sheet = UIActivityViewController(activityItems: urls, applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = share
            sheet.popoverPresentationController?.sourceRect = share.bounds
            sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: folder) }
            present(sheet, animated: true)
            return
        }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { [weak self] data, uti, _, _ in
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let ext = uti.flatMap { UTType($0)?.preferredFilenameExtension } ?? "jpg"
                let url = folder.appendingPathComponent("Depth-\(urls.count + 1).\(ext)")
                guard let data, (try? data.write(to: url, options: .atomic)) != nil else {
                    try? FileManager.default.removeItem(at: folder)
                    DispatchQueue.main.async { self?.failed() }
                    return
                }
                DispatchQueue.main.async {
                    guard let self, self.view.window != nil else { try? FileManager.default.removeItem(at: folder); return }
                    self.export(works.dropFirst(), to: folder, urls: urls + [url])
                }
            }
        }
    }
}

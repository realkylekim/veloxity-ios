import ImageIO
import UIKit

/// Pictures a reply points to. Fetching one tells its host that you read the reply. Wikimedia's come by themselves,
/// because that is where Veloxity looks for them. Any other host waits until you ask.
@MainActor enum PictureStore {
    private static let kept: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private static let plain: URLSession = {
        let setup = URLSessionConfiguration.ephemeral
        setup.httpShouldSetCookies = false
        setup.timeoutIntervalForRequest = 25
        setup.httpAdditionalHeaders = ["User-Agent": "Veloxity/1.0 (iOS)"]
        return .guarded(setup)
    }()
    /// The app sends pictures through Tor when the person browses through it.
    static var route: () async throws -> URLSession? = { nil }
    /// True when nothing may load by itself.
    static var waits: () -> Bool = { false }

    static func loaded(_ url: URL) -> UIImage? { kept.object(forKey: url as NSURL) }
    static func loadsAlone(_ url: URL) -> Bool { ["upload.wikimedia.org", "thumb.wikimedia.org"].contains(url.host() ?? "") && !waits() }
    static func image(_ url: URL) async -> UIImage? {
        if let ready = loaded(url) { return ready }
        guard let session = try? await route() ?? plain, let image = await fetch(url, session) else { return nil }
        kept.setObject(image, forKey: url as NSURL, cost: Int(image.size.width * image.size.height * 4))
        return image
    }
    private nonisolated static func fetch(_ url: URL, _ session: URLSession) async -> UIImage? {
        // The fragment holds the author. It is never sent.
        var plain = URLComponents(url: url, resolvingAgainstBaseURL: false)
        plain?.fragment = nil
        guard let address = plain?.url, let (file, response) = try? await session.download(from: address), (response as? HTTPURLResponse)?.statusCode == 200,
              let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= 16 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// One picture in its own shape, or up to four in a grid. The last one carries the number of the rest.
final class PictureBoard: UIView, PlateCard {
    private static let gap: CGFloat = 4
    private static func frames(_ count: Int, _ size: CGSize) -> [CGRect] {
        let w = (size.width - gap) / 2, h = (size.height - gap) / 2
        switch count {
        case 1: return [CGRect(origin: .zero, size: size)]
        case 2: return [CGRect(x: 0, y: 0, width: w, height: size.height), CGRect(x: w + gap, y: 0, width: w, height: size.height)]
        case 3: return [CGRect(x: 0, y: 0, width: w, height: size.height), CGRect(x: w + gap, y: 0, width: w, height: h), CGRect(x: w + gap, y: h + gap, width: w, height: h)]
        default: return (0..<4).map { CGRect(x: CGFloat($0 % 2) * (w + gap), y: CGFloat($0 / 2) * (h + gap), width: w, height: h) }
        }
    }
    static func height(_ all: [MarkdownBlock.Picture], _ width: CGFloat) -> CGFloat {
        if all.count == 1 {
            if let image = PictureStore.loaded(all[0].url) { return min(420, (width * image.size.height / max(1, image.size.width)).rounded()) + 8 }
            return PictureStore.loadsAlone(all[0].url) ? min(300, (width * 0.62).rounded()) + 8 : 72
        }
        return min(440, (width * (all.count == 2 ? 0.52 : 0.8)).rounded()) + 8
    }
    static func draw(_ all: [MarkdownBlock.Picture], font: UIFont, ink: UIColor, in box: CGRect) {
        let room = box.insetBy(dx: 0, dy: 4)
        if all.count == 1, PictureStore.loaded(all[0].url) == nil {
            return PlateBox.draw("photo", all[0].name, all[0].url.host() ?? "", ink: ink, in: CGRect(x: 0, y: box.midY - 36, width: box.width, height: 72))
        }
        UIBezierPath(roundedRect: room, cornerRadius: 16).addClip()
        for (item, frame) in zip(all, frames(all.count, room.size)) {
            let place = frame.offsetBy(dx: 0, dy: room.minY)
            TideTheme.ink.color.withAlphaComponent(0.055).setFill()
            UIRectFill(place)
            guard let image = PictureStore.loaded(item.url), let context = UIGraphicsGetCurrentContext() else { continue }
            context.saveGState(); context.clip(to: place)
            let scale = max(place.width / image.size.width, place.height / image.size.height), size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: place.midX - size.width / 2, y: place.midY - size.height / 2, width: size.width, height: size.height))
            context.restoreGState()
        }
    }

    var resized: (() -> Void)?
    private let all: [MarkdownBlock.Picture], ink: UIColor
    private let clip = UIView()
    private var tiles: [Tile] = []
    private let badge = UILabel()

    private final class Tile: UIControl {
        let picture = UIImageView(), item: MarkdownBlock.Picture, spinner = UIActivityIndicatorView(style: .medium)
        var failed = false
        var job: Task<Void, Never>?
        init(_ item: MarkdownBlock.Picture) {
            self.item = item
            super.init(frame: .zero)
            clipsToBounds = true
            picture.contentMode = .scaleAspectFill
            picture.isUserInteractionEnabled = false
            picture.image = PictureStore.loaded(item.url)
            addSubview(picture)
            spinner.hidesWhenStopped = true
            addSubview(spinner)
            isAccessibilityElement = true
            accessibilityLabel = item.name
            accessibilityTraits = [.image, .button]
            accessibilityIdentifier = "markdown-picture"
        }
        required init?(coder: NSCoder) { fatalError() }
        deinit { job?.cancel() }
        override func layoutSubviews() {
            super.layoutSubviews()
            picture.frame = bounds
            spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        override var isHighlighted: Bool { didSet { UIView.animate(withDuration: isHighlighted ? 0.1 : 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) { self.picture.alpha = self.isHighlighted ? 0.8 : 1 } } }
    }

    init(_ all: [MarkdownBlock.Picture], font: UIFont, ink: UIColor) {
        (self.all, self.ink) = (all, ink)
        super.init(frame: .zero)
        backgroundColor = .clear
        contentMode = .redraw
        clip.clipsToBounds = true
        clip.layer.cornerRadius = 16
        clip.layer.cornerCurve = .continuous
        addSubview(clip)
        tiles = all.prefix(4).enumerated().map { index, item in
            let tile = Tile(item)
            tile.addAction(UIAction { [weak self] _ in self?.tapped(index) }, for: .touchUpInside)
            clip.addSubview(tile)
            if tile.picture.image == nil, PictureStore.loadsAlone(item.url) { load(tile) }
            if all.count > 1 { tile.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.07) }
            return tile
        }
        if all.count > 4 {
            badge.text = L10n.number(all.count)
            badge.font = .face(ofSize: 14, weight: .semibold)
            badge.textColor = .white
            badge.textAlignment = .center
            badge.backgroundColor = UIColor.black.withAlphaComponent(0.55)
            badge.clipsToBounds = true
            badge.isUserInteractionEnabled = false
            clip.addSubview(badge)
            tiles.last?.accessibilityValue = L10n.number(all.count)
        }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        guard all.count == 1, let tile = tiles.first else { return }
        let shown = tile.picture.image != nil || PictureStore.loadsAlone(all[0].url)
        tile.backgroundColor = shown ? TideTheme.ink.color.withAlphaComponent(0.055) : .clear
        tile.accessibilityHint = shown ? nil : L10n.string("chat.picture.tap_to_load", table: .chat)
        setNeedsDisplay()
    }
    private func load(_ tile: Tile) {
        guard tile.job == nil else { return }
        tile.failed = false
        tile.spinner.startAnimating()
        tile.job = Task { [weak self, weak tile] in
            guard let url = tile?.item.url else { return }
            let image = await PictureStore.image(url)
            guard let self, let tile, !Task.isCancelled else { return }
            tile.job = nil
            tile.spinner.stopAnimating()
            tile.failed = image == nil
            if let image {
                tile.picture.image = image
                if window != nil, !UIAccessibility.isReduceMotionEnabled {
                    tile.picture.alpha = 0
                    UIView.animate(withDuration: 0.25, delay: 0, options: .allowUserInteraction) { tile.picture.alpha = 1 }
                }
                if all.count == 1 { resized?() }
            }
            refresh()
        }
        refresh()
    }
    private func tapped(_ index: Int) {
        let tile = tiles[index]
        if tile.picture.image == nil {
            // One tap asks for all of them.
            for tile in tiles where tile.picture.image == nil { load(tile) }
            return
        }
        guard let page = window?.rootViewController else { return }
        var top = page
        while let next = top.presentedViewController { top = next }
        top.present(PictureRoom(all, at: index), animated: true)
    }
    override func draw(_ rect: CGRect) {
        guard all.count == 1, let tile = tiles.first, tile.picture.image == nil, !PictureStore.loadsAlone(all[0].url) || tile.failed else { return }
        PlateBox.draw("photo", all[0].name, tile.failed ? L10n.string("chat.picture.did_not_load", table: .chat) : all[0].url.host() ?? "", ink: ink,
                      in: CGRect(x: 0, y: bounds.midY - 36, width: bounds.width, height: 72), hint: tile.failed || tile.job != nil ? nil : L10n.string("chat.picture.load", table: .chat))
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        clip.frame = bounds.insetBy(dx: 0, dy: 4)
        for (tile, frame) in zip(tiles, Self.frames(all.count, clip.bounds.size)) { tile.frame = frame }
        let size = badge.intrinsicContentSize, width = max(28, size.width + 16)
        badge.frame = CGRect(x: clip.bounds.width - width - 10, y: clip.bounds.height - 38, width: width, height: 28)
        badge.layer.cornerRadius = 14
    }
}

/// The pictures of one reply, full screen, one at a time, with who made each.
final class PictureRoom: UIViewController, UIScrollViewDelegate {
    private final class Leaf: UIScrollView, UIScrollViewDelegate {
        let picture = UIImageView()
        private var fitted = CGSize.zero
        init(_ item: MarkdownBlock.Picture) {
            super.init(frame: .zero)
            delegate = self
            maximumZoomScale = 5
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            picture.contentMode = .scaleAspectFit
            picture.isAccessibilityElement = true
            picture.accessibilityLabel = item.name
            picture.accessibilityTraits = .image
            addSubview(picture)
            let twice = UITapGestureRecognizer(target: self, action: #selector(closer))
            twice.numberOfTapsRequired = 2
            addGestureRecognizer(twice)
            Task { [weak self] in
                let image = await PictureStore.image(item.url)
                self?.picture.image = image ?? UIImage(icon: "photo.badge.exclamationmark")
                self?.fitted = .zero
                self?.setNeedsLayout()
            }
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard fitted != bounds.size, bounds.width > 0 else { return }
            fitted = bounds.size
            zoomScale = 1
            picture.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        @objc private func closer(_ tap: UITapGestureRecognizer) {
            if zoomScale > 1.01 { setZoomScale(1, animated: true); return }
            let point = tap.location(in: picture), size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }
    private let all: [MarkdownBlock.Picture]
    private var index: Int
    private let pages = UIScrollView(), name = UILabel(), credit = UILabel()
    private var leaves: [Int: Leaf] = [:]
    private var width: CGFloat = 0
    private lazy var close = GlyphButton("xmark", "Close") { [weak self] in self?.dismiss(animated: true) }
    private lazy var share = GlyphButton("square.and.arrow.up", "Share") { [weak self] in self?.hand() }
    private lazy var origin = GlyphButton("safari", "Open page") { [weak self] in self?.visit() }

    init(_ all: [MarkdownBlock.Picture], at index: Int) {
        (self.all, self.index) = (all, index)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .crossDissolve
        overrideUserInterfaceStyle = .dark
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.accessibilityIdentifier = "picture-room"
        pages.isPagingEnabled = true
        pages.showsHorizontalScrollIndicator = false
        pages.contentInsetAdjustmentBehavior = .never
        pages.delegate = self
        view.addSubview(pages)
        name.font = .face(forTextStyle: .headline)
        name.textColor = .white
        credit.font = .face(forTextStyle: .footnote)
        credit.textColor = UIColor.white.withAlphaComponent(0.72)
        for text in [name, credit] { text.numberOfLines = 3; text.adjustsFontForContentSizeCategory = true }
        let words = UIStackView(arrangedSubviews: [name, credit])
        words.axis = .vertical
        words.spacing = 3
        [words, close, share, origin].forEach { view.install($0) }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            close.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16), close.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            share.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16), share.topAnchor.constraint(equalTo: close.topAnchor),
            origin.trailingAnchor.constraint(equalTo: share.leadingAnchor, constant: -10), origin.topAnchor.constraint(equalTo: close.topAnchor),
            words.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 20), words.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -20),
            words.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -14)
        ])
        let down = UISwipeGestureRecognizer(target: self, action: #selector(leave))
        down.direction = .down
        view.addGestureRecognizer(down)
        show()
    }
    @objc private func leave() { if (leaves[index]?.zoomScale ?? 1) <= 1.01 { dismiss(animated: true) } }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard width != view.bounds.width else { return }
        width = view.bounds.width
        pages.frame = view.bounds
        pages.contentSize = CGSize(width: width * CGFloat(all.count), height: 1)
        pages.contentOffset.x = width * CGFloat(index)
        fill()
    }
    private func fill() {
        for at in max(0, index - 1)...min(all.count - 1, index + 1) {
            let leaf = leaves[at] ?? Leaf(all[at])
            if leaves[at] == nil { leaves[at] = leaf; pages.addSubview(leaf) }
            leaf.frame = CGRect(x: width * CGFloat(at), y: 0, width: width, height: view.bounds.height)
        }
        for (at, leaf) in leaves where abs(at - index) > 1 { leaf.removeFromSuperview(); leaves[at] = nil }
    }
    private func show() {
        name.text = all[index].name
        let author = all[index].url.fragment(percentEncoded: false)
        credit.text = [author?.hasPrefix("credit=") == true ? String(author!.dropFirst(7)) : all[index].url.host(), all.count > 1 ? L10n.number(index + 1) + " / " + L10n.number(all.count) : nil].compactMap { $0 }.joined(separator: "\n")
    }
    func scrollViewDidScroll(_ scroll: UIScrollView) {
        guard width > 0, scroll.isDragging || scroll.isDecelerating else { return }
        let next = min(all.count - 1, max(0, Int((scroll.contentOffset.x / width).rounded())))
        guard next != index else { return }
        index = next
        TouchFeedback.shared.play(.detent)
        fill(); show()
    }
    private func hand() {
        guard let image = leaves[index]?.picture.image else { return }
        let sheet = UIActivityViewController(activityItems: [image], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = share
        present(sheet, animated: true)
    }
    private func visit() {
        var parts = URLComponents(url: all[index].url, resolvingAgainstBaseURL: false)
        parts?.fragment = nil
        // A Wikimedia thumbnail has a page with its licence.
        let path = all[index].url.pathComponents
        if all[index].url.host() == "upload.wikimedia.org", let at = path.firstIndex(of: "thumb"), path.count > at + 3, let page = URL(string: "https://commons.wikimedia.org/wiki/")?.appending(path: "File:" + path[at + 3]) { UIApplication.shared.open(page) }
        else if let url = parts?.url { UIApplication.shared.open(url) }
    }
}

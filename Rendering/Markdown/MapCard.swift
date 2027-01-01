import MapKit
import UIKit

/// The places a reply talks about, on Apple's map.
final class MapCard: UIView {
    static func height(_ width: CGFloat) -> CGFloat { min(320, (width * 0.68).rounded()) + 12 }
    /// A map asks Apple for its tiles directly. When everything else goes through Tor it waits for a tap.
    static var waits: () -> Bool = { false }
    private let spots: [MarkdownBlock.Spot]
    private var map: MKMapView?
    private let expand = UIButton(type: .system)

    init(_ spots: [MarkdownBlock.Spot]) {
        self.spots = spots
        super.init(frame: .zero)
        backgroundColor = .clear
        contentMode = .redraw
        expand.setImage(UIImage(icon: "arrow.up.left.and.arrow.down.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)), for: .normal)
        expand.tintColor = TideTheme.ink.color
        expand.backgroundColor = TideTheme.button.color
        expand.layer.cornerRadius = 18
        expand.isAccessibilityElement = false
        expand.addAction(UIAction { [weak self] _ in self?.open() }, for: .touchUpInside)
        addSubview(expand)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(open)))
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "markdown-map"
        accessibilityLabel = L10n.string("chat.map.title", table: .chat) + ", " + spots.map(\.name).joined(separator: ", ")
        if !Self.waits() { start() }
        expand.isHidden = map == nil
    }
    required init?(coder: NSCoder) { fatalError() }
    override func accessibilityActivate() -> Bool { open(); return true }

    static func make(_ spots: [MarkdownBlock.Spot]) -> MKMapView {
        let map = MKMapView()
        map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
        map.pointOfInterestFilter = spots.count > 1 ? .excludingAll : .includingAll
        for spot in spots {
            let pin = MKPointAnnotation()
            pin.title = spot.name
            pin.coordinate = CLLocationCoordinate2D(latitude: spot.latitude, longitude: spot.longitude)
            map.addAnnotation(pin)
        }
        return map
    }
    static func frame(_ map: MKMapView, _ spots: [MarkdownBlock.Spot], animated: Bool, below: CGFloat = 30) {
        if spots.count == 1, let one = spots.first {
            map.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: one.latitude, longitude: one.longitude), latitudinalMeters: 5000, longitudinalMeters: 5000), animated: animated)
            return
        }
        let box = spots.reduce(MKMapRect.null) { $0.union(MKMapRect(origin: MKMapPoint(CLLocationCoordinate2D(latitude: $1.latitude, longitude: $1.longitude)), size: MKMapSize(width: 1, height: 1))) }
        map.setVisibleMapRect(box, edgePadding: UIEdgeInsets(top: 60, left: 44, bottom: below, right: 44), animated: animated)
    }
    static func tint(_ map: MKMapView, _ note: any MKAnnotation) -> MKAnnotationView? {
        guard note is MKPointAnnotation else { return nil }
        let pin = map.dequeueReusableAnnotationView(withIdentifier: "spot") as? MKMarkerAnnotationView ?? MKMarkerAnnotationView(annotation: note, reuseIdentifier: "spot")
        pin.annotation = note
        pin.markerTintColor = TideTheme.controlAccent.color
        pin.glyphImage = UIImage(icon: "mappin")
        pin.displayPriority = .required
        pin.titleVisibility = .visible
        return pin
    }
    private func start() {
        let map = Self.make(spots)
        map.delegate = self
        // The list keeps the finger. The big map is for moving around.
        map.isUserInteractionEnabled = false
        map.layer.cornerRadius = 18
        map.layer.cornerCurve = .continuous
        map.clipsToBounds = true
        insertSubview(map, belowSubview: expand)
        self.map = map
        expand.isHidden = false
        setNeedsLayout()
    }
    @objc private func open() {
        guard map != nil else { start(); setNeedsDisplay(); return }
        guard var top = window?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        TouchFeedback.shared.play(.expand)
        let room = MapRoom(spots)
        if !UIAccessibility.isReduceMotionEnabled { room.preferredTransition = .zoom { [weak self] _ in self } }
        top.present(room, animated: true)
    }
    override func draw(_ rect: CGRect) {
        guard map == nil else { return }
        PlateBox.draw("map", spots.map(\.name).joined(separator: ", "), L10n.string("chat.map.outside_tor", table: .chat), ink: TideTheme.ink.color,
                      in: CGRect(x: 0, y: bounds.midY - 36, width: bounds.width, height: 72), hint: L10n.string("chat.picture.load", table: .chat))
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let box = bounds.insetBy(dx: 0, dy: 6)
        expand.frame = CGRect(x: effectiveUserInterfaceLayoutDirection == .rightToLeft ? 10 : box.width - 46, y: box.minY + 10, width: 36, height: 36)
        guard let map, map.frame != box, box.width > 0 else { return }
        map.frame = box
        Self.frame(map, spots, animated: false)
    }
}
extension MapCard: MKMapViewDelegate {
    func mapView(_ map: MKMapView, viewFor note: any MKAnnotation) -> MKAnnotationView? { Self.tint(map, note) }
}

/// The same map, full screen, with the places in a row along the bottom.
final class MapRoom: UIViewController, MKMapViewDelegate {
    private let spots: [MarkdownBlock.Spot]
    private lazy var map = MapCard.make(spots)
    private let row = UIScrollView(), chips = UIStackView()
    private var chosen: Int?
    private var framed = false
    init(_ spots: [MarkdownBlock.Spot]) {
        self.spots = spots
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "map-room"
        map.delegate = self
        map.showsCompass = false
        view.install(map)
        map.pinEdges(to: view)
        let close = GlyphButton("xmark", "Close", circle: true) { [weak self] in self?.dismiss(animated: true) }
        let maps = GlyphButton("arrow.triangle.turn.up.right.diamond", "Open in Maps", circle: true) { [weak self] in self?.travel() }
        chips.spacing = 8
        for (index, spot) in spots.enumerated() {
            var look = UIButton.Configuration.glass().typed
            look.cornerStyle = .capsule
            look.title = spot.name
            look.baseForegroundColor = TideTheme.ink.color
            look.contentInsets = .init(top: 12, leading: 18, bottom: 12, trailing: 18)
            let chip = UIButton(configuration: look)
            chip.addAction(UIAction { [weak self] _ in self?.choose(index) }, for: .touchUpInside)
            chips.addArrangedSubview(chip)
        }
        row.showsHorizontalScrollIndicator = false
        row.contentInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        row.clipsToBounds = false
        row.install(chips)
        [row, close, maps].forEach { view.install($0) }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            close.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16), close.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            maps.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16), maps.topAnchor.constraint(equalTo: close.topAnchor),
            row.leadingAnchor.constraint(equalTo: view.leadingAnchor), row.trailingAnchor.constraint(equalTo: view.trailingAnchor), row.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -10),
            chips.topAnchor.constraint(equalTo: row.contentLayoutGuide.topAnchor), chips.bottomAnchor.constraint(equalTo: row.contentLayoutGuide.bottomAnchor),
            chips.leadingAnchor.constraint(equalTo: row.contentLayoutGuide.leadingAnchor), chips.trailingAnchor.constraint(equalTo: row.contentLayoutGuide.trailingAnchor),
            row.heightAnchor.constraint(equalTo: chips.heightAnchor)
        ])
        row.isHidden = spots.count < 2
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !framed, view.bounds.width > 0 else { return }
        framed = true
        MapCard.frame(map, spots, animated: false, below: 130)
    }
    private func choose(_ index: Int) {
        chosen = index
        TouchFeedback.shared.play(.detent)
        MapCard.frame(map, [spots[index]], animated: !UIAccessibility.isReduceMotionEnabled)
        if let pin = map.annotations.first(where: { $0.title == spots[index].name }) { map.selectAnnotation(pin, animated: true) }
    }
    private func travel() {
        let items = (chosen.map { [spots[$0]] } ?? spots).map { spot in
            let item = MKMapItem(location: CLLocation(latitude: spot.latitude, longitude: spot.longitude), address: nil)
            item.name = spot.name
            return item
        }
        MKMapItem.openMaps(with: items)
    }
    func mapView(_ map: MKMapView, viewFor note: any MKAnnotation) -> MKAnnotationView? { MapCard.tint(map, note) }
}

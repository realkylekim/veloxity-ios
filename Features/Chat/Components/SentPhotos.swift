import UIKit
import ImageIO

/// One picture in the conversation. The bitmap belongs to the cell: no
/// thumbnail of a temporary chat enters a shared cache, and a reused cell
/// cannot receive an old decode.
final class SentPhoto: UIControl {
    /// Proportions only, never pixels.
    private static var aspects:[UUID:CGFloat] = [:]
    static func aspect(of file:LocalAttachment,in source:ChatAttachments) -> CGFloat? {
        if let known = aspects[file.id] { return known }
        guard let size = source.proportions(of:file) else { return nil }
        let ratio = size.width/size.height
        aspects[file.id] = ratio
        return ratio
    }
    static let radius:CGFloat = 18
    private let picture = UIImageView()
    private var decoding:Task<Void,Never>?
    private var pixels = 0
    var open:(()->Void)?
    private var moving:Data?
    private var run = 0

    init(_ file:LocalAttachment) {
        super.init(frame:.zero)
        clipsToBounds = true
        layer.cornerCurve = .continuous
        layer.cornerRadius = Self.radius
        backgroundColor = TideTheme.floating.color
        picture.contentMode = .scaleAspectFill
        picture.isUserInteractionEnabled = false
        install(picture)
        picture.pinEdges(to:self)
        isAccessibilityElement = true
        accessibilityTraits = [.image,.button]
        accessibilityLabel = file.name
        accessibilityIdentifier = "sent-photo"
        addAction(UIAction { [weak self] _ in self?.open?() },for:.touchUpInside)
    }
    required init?(coder:NSCoder) { fatalError() }
    deinit { decoding?.cancel() }

    func load(_ file:LocalAttachment,from source:ChatAttachments,pixels:Int) {
        guard pixels > self.pixels else { return }
        self.pixels = pixels
        decoding?.cancel()
        decoding = Task { [weak self] in
            let bitmap = await source.thumbnail(file,pixels:pixels)
            guard !Task.isCancelled, let self else { return }
            guard let bitmap else {
                picture.contentMode = .center
                picture.tintColor = TideTheme.secondary.color
                picture.image = UIImage(icon:"photo.badge.exclamationmark")
                return
            }
            let first = picture.image == nil
            picture.image = UIImage(cgImage:bitmap)
            if moving == nil { moving = source.moving(file); if moving != nil { play() } }
            guard first, window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
            picture.alpha = 0
            UIView.animate(withDuration:0.16,delay:0,options:[.allowUserInteraction]) { self.picture.alpha = 1 }
        }
    }

    override func didMoveToWindow() { super.didMoveToWindow(); play() }
    /// A GIF moves while it is on screen, and rests when motion is reduced.
    private func play() {
        run += 1
        guard let moving, window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let mine = run
        CGAnimateImageDataWithBlock(moving as CFData,nil) { [weak self] _,frame,stop in
            guard let self, mine == run else { stop.pointee = true; return }
            picture.image = UIImage(cgImage:frame)
        }
    }

    override var isHighlighted:Bool {
        didSet {
            guard oldValue != isHighlighted else { return }
            let down = isHighlighted && !UIAccessibility.isReduceMotionEnabled
            UIView.animate(withDuration:down ? 0.12 : 0.22,delay:0,options:[.allowUserInteraction,.beginFromCurrentState,.curveEaseOut]) {
                self.transform = down ? CGAffineTransform(scaleX:0.97,y:0.97) : .identity
                self.picture.layer.opacity = self.isHighlighted ? 0.86 : 1
            }
        }
    }
}

/// The photos of one message. A single one keeps its own shape. Several share
/// a size and sit in short rows against the sender's side.
final class PhotoCluster: UIView {
    static let gap:CGFloat = 4
    let photos:[SentPhoto]
    private let frames:[CGRect]
    private let canvas:CGSize

    init(_ photos:[SentPhoto],aspects:[CGFloat],trailing:Bool) {
        self.photos = photos
        (frames,canvas) = Self.arrange(aspects,trailing:trailing)
        super.init(frame:.zero)
        photos.forEach { photo in
            photo.removeFromSuperview()
            addSubview(photo)
        }
        let width = widthAnchor.constraint(equalToConstant:canvas.width)
        // A narrow pane shrinks the whole cluster in proportion.
        width.priority = .init(998)
        NSLayoutConstraint.activate([width,heightAnchor.constraint(equalTo:widthAnchor,multiplier:canvas.height/canvas.width)])
        accessibilityIdentifier = "sent-photos"
    }
    required init?(coder:NSCoder) { fatalError() }

    static func arrange(_ aspects:[CGFloat],trailing:Bool) -> ([CGRect],CGSize) {
        let count = aspects.count
        if count == 1 {
            // Panoramas and long screenshots are cropped, never shrunk to a sliver.
            let ratio = min(1.9,max(0.62,aspects[0]))
            let size = ratio >= 1 ? CGSize(width:256,height:(256/ratio).rounded()) :
                CGSize(width:min(232,(308*ratio).rounded()),height:min(308,(232/ratio).rounded()))
            return ([CGRect(origin:.zero,size:size)],size)
        }
        let columns = count == 2 || count == 4 ? 2 : 3
        let side:CGFloat = columns == 2 ? 126 : 92
        let rows = (count + columns - 1)/columns
        let size = CGSize(width:CGFloat(columns)*(side+gap)-gap,height:CGFloat(rows)*(side+gap)-gap)
        let frames = (0..<count).map { index -> CGRect in
            let row = index/columns, inRow = min(columns,count-row*columns)
            let inset = trailing ? CGFloat(columns-inRow)*(side+gap) : 0
            return CGRect(x:inset+CGFloat(index%columns)*(side+gap),y:CGFloat(row)*(side+gap),width:side,height:side)
        }
        return (frames,size)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = canvas.width > 0 ? bounds.width/canvas.width : 1
        for (photo,frame) in zip(photos,frames) {
            photo.bounds = CGRect(x:0,y:0,width:frame.width*scale,height:frame.height*scale)
            photo.center = CGPoint(x:frame.midX*scale,y:frame.midY*scale)
        }
    }

    /// Only a photo takes a touch. The empty corner of a short row belongs to the list.
    override func hitTest(_ point:CGPoint,with event:UIEvent?) -> UIView? {
        let hit = super.hitTest(point,with:event)
        return hit === self ? nil : hit
    }
}

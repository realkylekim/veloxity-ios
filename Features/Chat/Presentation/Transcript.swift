import UIKit
import UniformTypeIdentifiers
import AVFoundation

private final class ReactionBadge: PressFeedbackButton {
    let icon: ReactionIcon
    init(_ index:Int) {
        icon = ReactionIcon(index)
        super.init(frame:.zero)
        var style = UIButton.Configuration.tideGlass()
        style.cornerStyle = .capsule
        style.contentInsets = .zero
        configuration = style
        install(icon)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant:46),
            heightAnchor.constraint(equalToConstant:34),
            icon.widthAnchor.constraint(equalToConstant:24),
            icon.heightAnchor.constraint(equalToConstant:24),
            icon.centerXAnchor.constraint(equalTo:centerXAnchor),
            icon.centerYAnchor.constraint(equalTo:centerYAnchor)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        bringSubviewToFront(icon)
    }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx:0,dy:min(0,(bounds.height-44)/2)).contains(point)
    }
}

/// Consecutive turns share their inside corners. Keep the outer silhouette round.
final class MessageSurface:UIView {
    private let surface = CAShapeLayer()
    var outgoing = false
    var pluginBubble = false
    // Only the temporary sending surface interpolates from the composer.
    var departureRadius:CGFloat?
    var arrival:CGFloat = 1
    var joinedAbove = false
    var joinedBelow = false

    override init(frame:CGRect) {
        super.init(frame:frame)
        registerForTraitChanges([UITraitUserInterfaceStyle.self,UITraitAccessibilityContrast.self,TideTheme.AccentTrait.self]) { (view:MessageSurface,_) in view.setNeedsLayout() }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if surface.superlayer == nil { layer.insertSublayer(surface,at:0) }
        let color = pluginBubble ? TideTheme.Pigment("DDF3FF","002A40").color : outgoing ? TideTheme.bubbleFill : TideTheme.Pigment("EDEEF2","222222").color
        surface.fillColor = color.resolvedColor(with:traitCollection).cgColor
        let start = departureRadius ?? TideTheme.messageRadius
        let radius = min(start + (TideTheme.messageRadius-start)*arrival, min(bounds.height,bounds.width)/2)

        let near = radius + (min(8,radius)-radius)*arrival
        let tl = !outgoing && joinedAbove ? near : radius
        let tr = outgoing && joinedAbove ? near : radius
        let bl = !outgoing && joinedBelow ? near : radius
        let br = outgoing && joinedBelow ? near : radius
        let w = bounds.width, h = bounds.height
        let path = UIBezierPath()
        path.move(to:CGPoint(x:tl,y:0))
        path.addArc(withCenter:CGPoint(x:w-tr,y:tr),radius:tr,startAngle:-.pi/2,endAngle:0,clockwise:true)
        // Grow a short, down-swept tip from the arc itself. The same
        // silhouette is used in the transcript, flight and lifted preview.
        let extensionAmount = outgoing && !joinedBelow && !pluginBubble ? min(1,max(0,arrival*3-2)) : 0
        let angle = CGFloat.pi/2 - 0.65*extensionAmount
        path.addArc(withCenter:CGPoint(x:w-br,y:h-br),radius:br,startAngle:0,endAngle:angle,clockwise:true)
        if extensionAmount > 0 {
            let join = path.currentPoint
            let size = min(br,22)*extensionAmount
            let tip = CGPoint(x:w-br+0.72*size,y:h+0.26*size)
            path.addCurve(to:tip,
                controlPoint1:CGPoint(x:join.x-sin(angle)*size*0.19,y:join.y+cos(angle)*size*0.19),
                controlPoint2:CGPoint(x:tip.x-0.17*size,y:tip.y-0.15*size))
            path.addCurve(to:CGPoint(x:w-br-0.13*size,y:h),
                controlPoint1:CGPoint(x:tip.x+0.12*size,y:tip.y+0.105*size),
                controlPoint2:CGPoint(x:w-br+0.15*size,y:h))
        }
        path.addArc(withCenter:CGPoint(x:bl,y:h-bl),radius:bl,startAngle:.pi/2,endAngle:.pi,clockwise:true)
        path.addArc(withCenter:CGPoint(x:tl,y:tl),radius:tl,startAngle:.pi,endAngle:1.5 * .pi,clockwise:true)
        path.close()
        surface.path = path.cgPath
    }
}

/// A recognizer installed on a table cell needs its own delegate. Let the
/// table and the drawer start immediately for every non-reply direction.
private final class QuotePanDelegate:NSObject,UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard let table = other.view as? UITableView else { return false }
        return other === table.panGestureRecognizer
    }
    weak var cell:TurnCell?
    func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        guard cell?.onQuote != nil, let pan = gesture as? UIPanGestureRecognizer else { return false }
        let distance = pan.translation(in:pan.view)
        let movement = abs(distance.x) + abs(distance.y) > 4 ? distance : pan.velocity(in:pan.view)
        guard let cell, movement.x * cell.quoteSide > abs(movement.y) * 1.3 else { return false }
        let start = pan.location(in:cell)
        // Where a swipe to the right opens the sidebar, a message is quoted by the opposite swipe.
        if cell.quoteSide < 0 { return cell.takesQuote(at:CGPoint(x:start.x-distance.x,y:start.y-distance.y)) }
        // The first points of the screen belong to the sidebar.
        guard start.x - distance.x > 26 else { return false }
        return cell.timeline || cell.takesQuote(at:CGPoint(x:start.x-distance.x,y:start.y-distance.y))
    }
}

final class TurnCell:UITableViewCell {
    private var photos: [UUID:SentPhoto] = [:]
    private static func isPhoto(_ file:LocalAttachment) -> Bool {
        file.mime.lowercased().hasPrefix("image/") ||
            UTType(filenameExtension:(file.name as NSString).pathExtension)?.conforms(to:.image) == true
    }
    private var photoFolder:URL?
    private let quoteGate = QuotePanDelegate()

    private let column = UIStackView()
    private lazy var quoteLeft = replyMark.leadingAnchor.constraint(equalTo:contentView.leadingAnchor,constant:16)
    private lazy var quoteRight = replyMark.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-16)
    /// 1 when a swipe to the right quotes, -1 when that swipe belongs to the sidebar.
    fileprivate var quoteSide:CGFloat { timeline ? 1 : -1 }
    fileprivate var timeline = false
    fileprivate let timestamp = UILabel()
    private var messageDate:Date?
    fileprivate func refreshClock() {
        timestamp.text = messageDate?.formatted(date:.omitted,time:.shortened)
        timestamp.sizeToFit()
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard timeline else { return }
        let center = messageView.convert(CGPoint(x:0,y:messageView.bounds.midY),to:self)
        timestamp.center = CGPoint(x:bounds.width+clockWidth-12-timestamp.bounds.width/2,y:center.y)
    }
    fileprivate var clockWidth:CGFloat = 96
    fileprivate func stopRebound() {
        column.layer.removeAnimation(forKey:"transform")
        timestamp.layer.removeAnimation(forKey:"transform")
    }
    fileprivate func reveal(_ amount:CGFloat) {
        let shift = CGAffineTransform(translationX:-amount,y:0)
        column.transform = shift
        timestamp.transform = shift
    }
    var onQuote:(()->Void)?
    private(set) weak var reactionBadge:UIButton?
    private(set) weak var reactionIcon:ReactionIcon?
    private(set) weak var dotIcon:ReactionIcon?
    var onReaction:((String)->Void)?
    var onBookmark:(()->Void)?
    /// Draws a file its own way. Without an answer it gets the usual card.
    var portray:((LocalAttachment)->UIView?)?
    func bookmarkMark(_ id:UUID) -> BookmarkMark? {
        column.arrangedSubviews.lazy.compactMap { $0 as? BookmarkMark }.first { $0.turn == id }
    }
    private(set) weak var bubbleView:UIView?
    var messageView:UIView { bubbleView ?? column }
    /// Where a swipe quotes the message.
    func takesQuote(at point:CGPoint) -> Bool {
        onQuote != nil && messageView.convert(messageView.bounds,to:self).insetBy(dx:-10,dy:-8).contains(point)
    }
    /// Call after `render`, which rebuilds the column.
    func show(_ errands:[Project.Errand],open:@escaping (UUID)->Void) {
        guard !errands.isEmpty else { return }
        let chips = ErrandChips(errands,open:open)
        if let last = column.arrangedSubviews.last { column.setCustomSpacing(6,after:last) }
        column.addArrangedSubview(chips)
        chips.widthAnchor.constraint(lessThanOrEqualTo:contentView.widthAnchor,multiplier:0.84).isActive = true
    }
    /// Call after `render`. The cards stay above the row of small buttons.
    func show(_ acts:[TurnAct],undone:@escaping (TurnAct)->Void) {
        for act in acts {
            let card = ActCard(act,undone:undone)
            if let last = column.arrangedSubviews.last { column.setCustomSpacing(10,after:last) }
            column.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo:contentView.widthAnchor,constant:-40).isActive = true
        }
    }
    /// Everything that was read for the answer, as one small row.
    func show(_ sources:[TurnSource],open:@escaping ()->Void) {
        let row = SourceRow(sources,open:open)
        if let last = column.arrangedSubviews.last { column.setCustomSpacing(10,after:last) }
        column.addArrangedSubview(row)
        row.widthAnchor.constraint(lessThanOrEqualTo:contentView.widthAnchor,constant:-40).isActive = true
        sourceRow = row
    }
    private(set) weak var sourceRow:SourceRow?
    fileprivate private(set) var turnID:UUID?
    fileprivate private(set) var fileViews:[UIView] = []

    // Token updates replace cells. Continue the original arrival at the same
    // media time so reconfiguration can never start another entrance.
    func arrive(since start:CFTimeInterval,typing:Bool) {
        let duration = UIAccessibility.isReduceMotionEnabled ? 0.1 : typing ? 0.18 : 0.24
        guard CACurrentMediaTime()-start < duration else { return }
        let fade = CABasicAnimation(keyPath:"opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [fade]
        if !UIAccessibility.isReduceMotionEnabled {
            let rise = CABasicAnimation(keyPath:"transform.translation.y")
            rise.isAdditive = true
            rise.fromValue = typing ? 5 : 9
            rise.toValue = 0
            group.animations?.append(rise)
        }
        group.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.8,0.24,1)
        group.duration = duration
        group.beginTime = column.layer.convertTime(start,from:nil)
        column.layer.add(group,forKey:"arrival")
    }
    private let replyMark = UIVisualEffectView(effect:glassMaterial())
    private lazy var swipe = UIPanGestureRecognizer(target:self,action:#selector(dragToQuote))
    private var ready = false

    override func prepareForReuse() {
        super.prepareForReuse()
        photos.removeAll()
        fileViews.removeAll()
        turnID = nil
        timestamp.layer.removeAllAnimations()
        timestamp.transform = .identity
        contentView.alpha = 1
        onQuote = nil
        bubbleView = nil
        onReaction = nil
        onBookmark = nil
        replyMark.transform = .identity
        swipe.isEnabled = false
        swipe.isEnabled = true
        ready = false
        contentView.layer.removeAllAnimations()
        contentView.transform = .identity
        column.layer.removeAllAnimations()
        replyMark.layer.removeAllAnimations()
        column.transform = .identity
        replyMark.alpha = 0
    }

    @objc private func dragToQuote() {
        let trigger:CGFloat = 64
        let side = quoteSide, distance = max(0,swipe.translation(in:self).x * side)
        let progress = min(1,distance/trigger)
        let reduce = UIAccessibility.isReduceMotionEnabled
        switch swipe.state {
        case .began,.changed:
            if distance >= trigger && !ready { TouchFeedback.shared.play(.detent,velocity:swipe.velocity(in:self).x,distance:distance) }
            ready = distance >= (ready ? trigger - 10 : trigger)
            let overshoot = max(0,distance-trigger)
            let shift = min(trigger,distance) + 48 * overshoot / (overshoot + 90)
            column.transform = CGAffineTransform(translationX:reduce ? 0 : shift * side,y:0)
            replyMark.alpha = progress
            replyMark.tintColor = ready ? TideTheme.controlAccent.color : TideTheme.secondary.color
            let scale = reduce ? 1 : 0.65 + min(1,progress*1.2)*0.35
            replyMark.transform = CGAffineTransform(scaleX:scale,y:scale)
        case .ended,.failed,.cancelled:
            let commit = swipe.state == .ended && distance >= (ready ? trigger - 10 : trigger)
            ready = false
            UIView.animate(withDuration:reduce ? 0.1 : 0.34,delay:0,usingSpringWithDamping:0.82,initialSpringVelocity:0,
                           options:[.beginFromCurrentState,.allowUserInteraction]) {
                self.column.transform = .identity
                self.replyMark.alpha = 0
            }
            if commit { onQuote?() }
        default: break
        }
    }
    private var left:NSLayoutConstraint!, right:NSLayoutConstraint!, top:NSLayoutConstraint!
    private lazy var userWidth = column.widthAnchor.constraint(lessThanOrEqualTo:contentView.widthAnchor,multiplier:0.80)
    private lazy var answerMargin = column.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-20)
    private lazy var answerEnd = column.widthAnchor.constraint(lessThanOrEqualTo:contentView.widthAnchor,multiplier:0.82)
    fileprivate weak var metadata:UIView?
    private static let time:DateFormatter = {
        let format = DateFormatter()
        format.locale = .autoupdatingCurrent
        format.dateStyle = .none
        format.setLocalizedDateFormatFromTemplate("jm")
        return format
    }()
    override init(style:UITableViewCell.CellStyle,reuseIdentifier:String?) {
        super.init(style:style,reuseIdentifier:reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        column.axis = .vertical
        column.spacing = 4
        contentView.install(column)
        timestamp.font = .digits(ofSize:12,weight:.regular)
        timestamp.textColor = TideTheme.secondary.color
        timestamp.isAccessibilityElement = false
        timestamp.isUserInteractionEnabled = false
        addSubview(timestamp)
        quoteGate.cell = self
        swipe.delegate = quoteGate
        swipe.maximumNumberOfTouches = 1
        addGestureRecognizer(swipe)
        let glyph = UIImageView(image:MessageGlyph.image("text.quote"))
        glyph.contentMode = .center
        replyMark.contentView.install(glyph)
        glyph.pinEdges(to:replyMark.contentView)
        replyMark.clipsToBounds = true
        if replyMark.effect == nil { replyMark.backgroundColor = TideTheme.button.color }
        replyMark.layer.cornerRadius = 17
        replyMark.alpha = 0
        replyMark.isAccessibilityElement = false
        contentView.install(replyMark)
        NSLayoutConstraint.activate([
            replyMark.widthAnchor.constraint(equalToConstant:34),replyMark.heightAnchor.constraint(equalToConstant:34),

            replyMark.centerYAnchor.constraint(equalTo:column.centerYAnchor)
        ])
        left = column.leadingAnchor.constraint(equalTo:contentView.leadingAnchor,constant:20)
        right = column.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-18)
        top = column.topAnchor.constraint(equalTo:contentView.topAnchor,constant:12)
        // While a row is being replaced the table still holds its old height. The message keeps its own and leaves the rest empty.
        let bottom = column.bottomAnchor.constraint(equalTo:contentView.bottomAnchor,constant:-2)
        bottom.priority = .init(999)
        NSLayoutConstraint.activate([top,bottom])
    }
    required init?(coder:NSCoder) { fatalError() }

    func render(_ turn:LocalTurn, formatted:NSAttributedString?, cost:Int?, above:Bool, below:Bool,
                showsTime:Bool,streaming:Bool,plainAnswer:Bool = false,receipt:Date? = nil,timeline:Bool = false,showDelivery:Bool = true,presence:Bool = true,effort:String = "auto", workingIcon:String? = nil, retry:(()->Void)?, attachments:ChatAttachments? = nil, onReply:((UUID)->Void)? = nil, onShare:((LocalAttachment)->Void)? = nil, onFile:@escaping(LocalAttachment)->Void) {
        turnID = turn.id
        self.timeline = timeline
        quoteLeft.isActive = false; quoteRight.isActive = false
        (timeline ? quoteLeft : quoteRight).isActive = true
        messageDate = timeline ? turn.at.map { Date(timeIntervalSince1970:Double($0)/1000) } : nil
        timestamp.isHidden = messageDate == nil
        if timeline { refreshClock() }
        fileViews.removeAll()
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let outgoing = turn.role == "user"
        let tool = turn.plugin.flatMap(ComposerPlugin.init(rawValue:))
        let generated = !outgoing && tool == .image
        let hasBody = turn.role == "assistant" ? turn.content.contains { !$0.isWhitespace } : !turn.content.isEmpty
        let previousPhotos = photoFolder == attachments?.folder ? photos : [:]
        photoFolder = attachments?.folder
        photos.removeAll()
        bubbleView = nil
        top.constant = above ? 2 : 13
        left.isActive = false
        right.isActive = false
        let article = plainAnswer && !outgoing && hasBody
        answerMargin.isActive = false
        userWidth.isActive = outgoing
        answerEnd.isActive = !outgoing && !generated && !article
        answerMargin.isActive = article
        (outgoing ? right : left).isActive = true
        column.alignment = outgoing ? .trailing : .leading
        if !hasBody,let reply = turn.replyTo {
            column.addArrangedSubview(ReplyStrip(reply,inside:false,jump:{ onReply?(reply.id) }))
        }
        // Pictures stand on their own above the words that came with them.
        var pictures:[SentPhoto] = [], shapes:[CGFloat] = []
        if !generated, let attachments {
            // Without a local copy there is nothing to show. It stays a file
            // button until the user opens it.
            let found = turn.files.compactMap { file in
                Self.isPhoto(file) ? SentPhoto.aspect(of:file,in:attachments).map { (file,$0) } : nil
            }
            for (file,ratio) in found {
                let photo = previousPhotos[file.id] ?? SentPhoto(file)
                photo.open = { onFile(file) }
                photo.load(file,from:attachments,pixels:found.count == 1 ? 924 : 560)
                photos[file.id] = photo
                pictures.append(photo)
                shapes.append(ratio)
            }
        }
        if !pictures.isEmpty {
            let cluster = PhotoCluster(pictures,aspects:shapes,trailing:outgoing)
            column.addArrangedSubview(cluster)
            cluster.widthAnchor.constraint(lessThanOrEqualTo:contentView.widthAnchor,multiplier:0.74).isActive = true
            column.setCustomSpacing(6,after:cluster)
            if !hasBody && turn.files.count == pictures.count { bubbleView = cluster }
        }
        if hasBody {
            let body = UILabel()
            body.numberOfLines = 0
            body.font = .face(forTextStyle:.body)
            body.adjustsFontForContentSizeCategory = true
            body.accessibilityHint = L10n.string("accessibility.transcript.hold_for_message_actions", table: .accessibility)
            body.textColor = outgoing ? TideTheme.bubbleInk : TideTheme.ink.color
            if outgoing,let tool {
                body.attributedText = tool.inlineTitle(turn.content)
            } else if let formatted { body.attributedText = formatted }
            else { body.text = turn.content }
            if !outgoing { body.isUserInteractionEnabled = true; body.addGestureRecognizer(LinkTap(body)) }
            if !outgoing {
                let response = NSMutableAttributedString(attributedString:body.attributedText ?? NSAttributedString(string:turn.content))
                // Some streams begin with blank lines after the reasoning
                // boundary. Keep indentation of the first real line and do
                // not modify the stored turn, its formatting, or user input.
                let text = response.string
                if turn.role == "assistant", let first = text.firstIndex(where:{ !$0.isWhitespace }),
                   let newline = text[..<first].lastIndex(where:{ $0.isNewline }) {
                    response.deleteCharacters(in:NSRange(text.startIndex...newline,in:text))
                }
                // Lists, quotes and headings bring their own.
                response.enumerateAttribute(.paragraphStyle,in:NSRange(location:0,length:response.length)) { current,range,_ in
                    guard current == nil else { return }
                    let style = NSMutableParagraphStyle()
                    style.lineSpacing = 2
                    style.paragraphSpacing = 3
                    response.addAttribute(.paragraphStyle,value:style,range:range)
                }
                body.attributedText = response
            }
            TaiwanFlag.apply(to: body)
            if article {
                if let reply = turn.replyTo {
                    column.addArrangedSubview(ReplyStrip(reply,inside:false,jump:{ onReply?(reply.id) }))
                }
                let text = AnswerTextView()
                text.backgroundColor = .clear
                text.isEditable = false
                text.isSelectable = true
                text.isScrollEnabled = false
                text.textContainerInset = .zero
                text.textContainer.lineFragmentPadding = 0
                text.adjustsFontForContentSizeCategory = true
                text.attributedText = body.attributedText
                if turn.content.contains(TaiwanFlag.symbol) { text.accessibilityLabel = body.accessibilityLabel }
                text.accessibilityIdentifier = "chat-answer"
                column.addArrangedSubview(text)
                text.widthAnchor.constraint(equalTo:column.widthAnchor).isActive = true
                bubbleView = text
            } else {
                let bubble = MessageSurface()
                bubbleView = bubble
                bubble.outgoing = outgoing
                bubble.pluginBubble = outgoing && tool != nil
                bubble.joinedAbove = above
                bubble.joinedBelow = below || turn.files.contains { photos[$0.id] == nil }
                column.addArrangedSubview(bubble)
                bubble.install(body)
                if let reply = turn.replyTo {
                    let strip = ReplyStrip(reply,inside:true,jump:{ onReply?(reply.id) })
                    bubble.install(strip)
                    NSLayoutConstraint.activate([
                        strip.topAnchor.constraint(equalTo:bubble.topAnchor,constant:9),
                        strip.leadingAnchor.constraint(equalTo:bubble.leadingAnchor,constant:11),
                        strip.trailingAnchor.constraint(equalTo:bubble.trailingAnchor,constant:-11),
                        body.topAnchor.constraint(equalTo:strip.bottomAnchor,constant:6)
                    ])
                } else { body.topAnchor.constraint(equalTo:bubble.topAnchor,constant:11).isActive = true }
                NSLayoutConstraint.activate([
                    body.leadingAnchor.constraint(equalTo:bubble.leadingAnchor,constant:15),
                    body.trailingAnchor.constraint(equalTo:bubble.trailingAnchor,constant:-15),
                    body.bottomAnchor.constraint(equalTo:bubble.bottomAnchor,constant:-11)
                ])
            }
        }
        for file in turn.files {
            if let photo = photos[file.id] {
                fileViews.append(photo)
                continue
            }
            if let own = portray?(file) {
                fileViews.append(own)
                column.addArrangedSubview(own)
                if !hasBody && turn.files.count == 1 { bubbleView = own }
                continue
            }
            var card = UIButton.Configuration.filled().typed
            card.baseBackgroundColor = TideTheme.floating.color
            card.baseForegroundColor = TideTheme.ink.color
            card.cornerStyle = .fixed
            card.background.cornerRadius = 21
            card.image = UIImage(icon:file.mime == "application/pdf" ? "doc.richtext" : "doc.text",
                                 withConfiguration:UIImage.SymbolConfiguration(pointSize:23,weight:.medium))
            card.imageColorTransformer = .init { _ in file.mime == "application/pdf" ? .systemRed : TideTheme.controlAccent.color }
            card.imagePadding = 14
            card.contentInsets = .init(top:12,leading:16,bottom:12,trailing:16)
            card.titleLineBreakMode = .byCharWrapping
            card.title = file.name
            let size = file.size.map { ByteCountFormatter.string(fromByteCount:Int64($0),countStyle:.file) }
            card.subtitle = [(file.name as NSString).pathExtension.uppercased(),size].compactMap{$0}.filter{!$0.isEmpty}.joined(separator:" · ")
            card.subtitleTextAttributesTransformer = .init { input in
                var result = input
                result.foregroundColor = TideTheme.reply.color
                result.font = .face(forTextStyle:.footnote)
                return result
            }
            card.titleAlignment = .leading
            let button = PressFeedbackButton(configuration:card,primaryAction:UIAction { _ in onFile(file) })
            if generated,Self.isPhoto(file),let attachments {
                let result = InlinePicture(file,source:attachments,open:{ onFile(file) },share:{ onShare?(file) })
                column.addArrangedSubview(result)
                result.widthAnchor.constraint(equalTo:contentView.widthAnchor,constant:-40).isActive = true
                continue
            }
            fileViews.append(button)
            column.addArrangedSubview(button)
        }
        let mine = turn.reaction.flatMap { emoji in LocalTurn.reactions.firstIndex(of:emoji).map { ($0,emoji) } }
        let theirs = outgoing ? turn.dotReaction.flatMap { emoji in LocalTurn.reactions.firstIndex(of:emoji).map { ($0,emoji) } } : nil
        if mine != nil || theirs != nil {
            let badges = UIStackView()
            badges.spacing = 4
            if let (index,emoji) = theirs {
                let badge = ReactionBadge(index)
                dotIcon = badge.icon
                badge.isUserInteractionEnabled = false
                badge.accessibilityTraits = .staticText
                badge.accessibilityIdentifier = "dot-reaction-" + emoji
                badge.accessibilityLabel = String(format:L10n.string("accessibility.transcript.dot_reacted", table: .accessibility),BotProfile.current.name,emoji)
                badges.addArrangedSubview(badge)
            }
            if let (index,emoji) = mine {
                let badge = ReactionBadge(index)
                reactionBadge = badge
                reactionIcon = badge.icon
                badge.accessibilityIdentifier = "message-reaction-" + emoji
                badge.accessibilityLabel = L10n.string("accessibility.transcript.remove_reaction", table: .accessibility) + " " + emoji
                badge.addAction(UIAction { [weak self] _ in self?.onReaction?(emoji) },for:.touchUpInside)
                badges.addArrangedSubview(badge)
            }
            let anchor = column.arrangedSubviews.last
            let strip = UIView()
            strip.install(badges)
            column.addArrangedSubview(strip)
            if let anchor {
                column.setCustomSpacing(article ? 2 : -14,after:anchor)
                let align = strip.widthAnchor.constraint(equalTo:anchor.widthAnchor)
                align.priority = .defaultHigh
                align.isActive = true
            }
            NSLayoutConstraint.activate([
                strip.widthAnchor.constraint(greaterThanOrEqualTo:badges.widthAnchor,constant:2),
                strip.heightAnchor.constraint(equalToConstant:44),
                badges.centerYAnchor.constraint(equalTo:strip.centerYAnchor),
                outgoing ? badges.leadingAnchor.constraint(equalTo:strip.leadingAnchor,constant:5)
                         : badges.trailingAnchor.constraint(equalTo:strip.trailingAnchor,constant:-5)
            ])
            strip.setContentHuggingPriority(.required,for:.horizontal)
        }
        if streaming {
            if !presence { return }
            if !hasBody && turn.files.isEmpty {
                if generated {
                    let pending = ImageWorkField()
                    column.addArrangedSubview(pending)
                    pending.widthAnchor.constraint(equalTo:contentView.widthAnchor,constant:-40).isActive = true
                } else if let workingIcon {
                    column.addArrangedSubview(DotProgressBubble(icon:workingIcon))
                } else {
                    column.addArrangedSubview(ThinkingMotion(ultra:effort == "ultra"))
                }
            } else {
                column.addArrangedSubview(label(workingIcon == nil ? "Replying…" : L10n.string("chat.transcript.typing", table: .chat),.meta,color:TideTheme.secondary))
            }
        } else if turn.failed == true || (!hasBody && turn.files.isEmpty) {
            let hint = label(turn.replyError ?? L10n.string("chat.message_actions.reply_interrupted", table: .chat),.meta,color:TideTheme.reply)
            column.addArrangedSubview(hint)
            if let retry {
                var config = UIButton.Configuration.gray().typed
                config.image = glyph("retry")
                config.imagePadding = 8
                config.title = L10n.string("chat.native_rooms.retry", table: .chat)
                config.baseForegroundColor = TideTheme.ink.color
                config.contentInsets = .init(top:11,leading:16,bottom:11,trailing:16)
                let button = PressFeedbackButton(configuration:config,primaryAction:UIAction { _ in retry() })
                button.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
                column.addArrangedSubview(button)
            }
        }
        let clock = showsTime && !below && !streaming ? turn.at.map { Self.time.string(from:Date(timeIntervalSince1970:Double($0)/1000)) } : nil
        let read = outgoing ? receipt.map { timeline ? L10n.string("chat.transcript.read", table: .chat) : L10n.string("chat.transcript.read", table: .chat)+" "+Self.time.string(from:$0) } : nil
        let delivery = showDelivery && outgoing && !below && turn.delivery?.cancelled == false ?
            (turn.delivery?.run == nil ? L10n.string("chat.transcript.sent", table: .chat) : L10n.string("chat.transcript.delivered", table: .chat)) : nil
        let parts = [cost.map { String(format:"$%.6f",Double($0)/1_000_000) },read ?? delivery ?? clock].compactMap{$0}
        if turn.bookmarked {
            let mark = BookmarkMark(turn.id) { [weak self] in self?.onBookmark?() }
            metadata = mark
            column.addArrangedSubview(mark)
        }
        if !parts.isEmpty {
            let meta = label(parts.joined(separator:" · "),.meta,color:TideTheme.secondary)
            meta.font = UIFontMetrics(forTextStyle:.caption1).scaledFont(for:.digits(ofSize:12,weight:.regular))
            meta.textAlignment = outgoing ? .right : .left
            if outgoing, !below, turn.reaction == nil, turn.dotReaction == nil, let surface = bubbleView as? MessageSurface,
               column.arrangedSubviews.last === surface, !surface.pluginBubble {
                column.setCustomSpacing(9,after:surface)
            }
            if metadata == nil { metadata = meta }
            column.addArrangedSubview(meta)
        }
    }

    /// Who wrote it, above, and where it has got to, below.
    func sign(_ name:String?,_ fate:String?) {
        func line(_ text:String,_ inset:CGFloat) -> UIView {
            let mark = label(text,.meta,color:TideTheme.secondary)
            mark.text = text
            mark.font = UIFontMetrics(forTextStyle:.caption1).scaledFont(for:.digits(ofSize:12,weight:.medium))
            let box = UIView()
            box.install(mark)
            NSLayoutConstraint.activate([
                mark.leadingAnchor.constraint(equalTo:box.leadingAnchor,constant:inset),
                mark.trailingAnchor.constraint(equalTo:box.trailingAnchor,constant:-inset),
                mark.topAnchor.constraint(equalTo:box.topAnchor),mark.bottomAnchor.constraint(equalTo:box.bottomAnchor)
            ])
            return box
        }
        if let name { column.insertArrangedSubview(line(name,15),at:0) }
        guard let fate else { return }
        if let last = column.arrangedSubviews.last { column.setCustomSpacing(9,after:last) }
        let mark = line(fate,0)
        metadata = mark
        column.addArrangedSubview(mark)
    }

    func addReplyBar(_ bar:ReplyBar) {
        let index = metadata.flatMap { column.arrangedSubviews.firstIndex(of:$0) } ?? column.arrangedSubviews.count
        let inset = UIView()
        column.insertArrangedSubview(inset,at:index)
        inset.install(bar)
        // Align the first glyph's ink edge with bubble text (+15pt) or flush article text (0pt).
        let isBubble = bubbleView is MessageSurface
        let leadingOffset: CGFloat = isBubble ? 6.5 : -7.5
        NSLayoutConstraint.activate([
            inset.widthAnchor.constraint(equalTo:column.widthAnchor),
            bar.leadingAnchor.constraint(equalTo:inset.leadingAnchor,constant:leadingOffset),
            bar.trailingAnchor.constraint(lessThanOrEqualTo:inset.trailingAnchor),
            bar.topAnchor.constraint(equalTo:inset.topAnchor,constant:2),
            bar.bottomAnchor.constraint(equalTo:inset.bottomAnchor)
        ])
        column.setCustomSpacing(0,after:inset)
    }
}

/// Fade the transcript only where the floating controls overlap its scrollable viewport.
/// A short feather across the composer keeps moving lines from competing
/// with its placeholder. The system scroll edge still handles the safe area.
final class TranscriptEdge: UIVisualEffectView {
    private let falloff = CAGradientLayer()
    init(top: Bool) {
        super.init(effect:UIBlurEffect(style:.systemUltraThinMaterial))
        isUserInteractionEnabled = false
        isHidden = true
        let maskView = UIView()
        maskView.layer.addSublayer(falloff)
        mask = maskView
        let opacity: [CGFloat] = [0,0.12,0.62,0.98,top ? 1 : 0.65,top ? 1 : 0]
        falloff.colors = opacity.map { UIColor.black.withAlphaComponent($0).cgColor }
        falloff.locations = [0,0.12,0.26,0.39,0.65,1]
        falloff.startPoint = CGPoint(x:0.5,y:top ? 1 : 0)
        falloff.endPoint = CGPoint(x:0.5,y:top ? 0 : 1)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() {
        guard let mask else { super.layoutSubviews(); return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = bounds
        falloff.frame = bounds
        CATransaction.commit()
        super.layoutSubviews()
    }
}

@MainActor private final class TimelineGesture: NSObject, UIGestureRecognizerDelegate {
    weak var table:TranscriptTable?
    private var start:CGFloat = 0
    private var width:CGFloat = 0
    func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer, let table, table.chatting else { return false }
        let velocity = pan.velocity(in:table)
        return -velocity.x > abs(velocity.y)*1.35
    }
    @objc func pan(_ gesture:UIPanGestureRecognizer) {
        guard let table else { return }
        let cells = table.visibleCells.compactMap { $0 as? TurnCell }
        switch gesture.state {
        case .began,.changed:
            if gesture.state == .began {
                start = max(0,-(cells.first?.timestamp.layer.presentation()?.affineTransform().tx ?? 0))
                for cell in cells { cell.refreshClock() }
                width = max(76,(cells.map { $0.timestamp.bounds.width }.max() ?? 0)+24)
                for cell in cells {
                    cell.stopRebound()
                    cell.clockWidth = width
                    cell.layoutIfNeeded()
                }
            }
            let distance = max(0,start-gesture.translation(in:table).x)
            let extra = max(0,distance-width)
            table.clockOffset = min(width,distance)+18*extra/(extra+60)
            UIView.performWithoutAnimation {
                for cell in cells { cell.reveal(table.clockOffset) }
            }
        default:
            table.clockOffset = 0
            let reduce = UIAccessibility.isReduceMotionEnabled
            UIView.animate(withDuration:reduce ? 0.12 : 0.38,delay:0,usingSpringWithDamping:0.91,
                           initialSpringVelocity:max(0,min(5,gesture.velocity(in:table).x/max(1,width))),
                           options:[.allowUserInteraction,.beginFromCurrentState]) {
                for cell in cells { cell.reveal(0) }
            }
        }
    }
}

final class TranscriptTable: UITableView {
    private let timelineGesture = TimelineGesture()
    fileprivate var clockOffset:CGFloat = 0
    fileprivate weak var timelineIdentity:UIView?
    func installTimelineGesture(identity:UIView) {
        timelineIdentity = identity
        timelineGesture.table = self
        let gesture = UIPanGestureRecognizer(target:timelineGesture,action:#selector(TimelineGesture.pan(_:)))
        gesture.maximumNumberOfTouches = 1
        gesture.delegate = timelineGesture
        addGestureRecognizer(gesture)
        panGestureRecognizer.require(toFail:gesture)
    }

    private let fade = CAGradientLayer()
    var anchorLatest = false

    /// Rebase the visible turns across self-sizing and the end-of-list anchor.
    /// Receipts have an independent origin when the reaction strip disappears.
    func removeReaction(at path:IndexPath, follow:()->Void) {
        let previous = visibleCells.compactMap { cell -> (UUID, CGFloat, CGFloat?)? in
            guard let cell = cell as? TurnCell, let id = cell.turnID else { return nil }
            let receiptY = cell.metadata.map { $0.convert(.zero,to:window).y }
            return (id,cell.convert(.zero,to:window).y,receiptY)
        }
        UIView.performWithoutAnimation {
            reloadRows(at:[path],with:.none)
            layoutIfNeeded()
            follow()
        }
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        func restore(_ view:UIView, by offset:CGFloat) {
            guard abs(offset) > 0.5 else { return }
            let slide = CABasicAnimation(keyPath:"position.y")
            slide.isAdditive = true
            slide.fromValue = offset
            slide.toValue = 0
            slide.duration = 0.24
            slide.timingFunction = CAMediaTimingFunction(controlPoints:0.22,0.74,0.26,1)
            view.layer.add(slide,forKey:"reaction-reflow")
        }
        for case let cell as TurnCell in visibleCells {
            guard let (_,y,receiptY) = previous.first(where:{ $0.0 == cell.turnID }) else { continue }
            let delta = y - cell.convert(.zero,to:window).y
            restore(cell.contentView,by:delta)
            if let meta = cell.metadata, let receiptY {
                restore(meta,by:receiptY - meta.convert(.zero,to:window).y - delta)
            }
        }
    }

    /// Let only the message particles remain at the old position. UIKit otherwise
    /// retains the removed cell and its obsolete reply bar during the animation.
    func closeMessageGap(at index:Int,after handoff:MessageDust.Handoff?) {
        let removedHeight = rectForRow(at:IndexPath(row:index,section:0)).height
        let oldOffset = contentOffset.y
        let previous = visibleCells.reduce(into:[Int:CGFloat]()) { positions,cell in
            if let row = indexPath(for:cell)?.row {
                positions[row] = cell.frame.minY - contentOffset.y
            }
        }
        UIView.performWithoutAnimation {
            // A delete + neighbour reload leaves UIKit's retiring row in the
            // hierarchy for one frame, even with .none. Rebuild visible cells
            // together, retaining the screen anchor across self-sizing estimates.
            let anchor = previous.keys.filter { $0 != index }.min()
            reloadData()
            if let anchor,let y = previous[anchor] {
                let next = IndexPath(row:anchor > index ? anchor-1 : anchor,section:0)
                let position = y - (anchor > index ? removedHeight : 0)
                scrollToRow(at:next,at:.top,animated:false)
                layoutIfNeeded()
                let proposed = rectForRow(at:next).minY - position
                let limit = contentSize.height - bounds.height + adjustedContentInset.bottom
                contentOffset.y = max(-adjustedContentInset.top,min(limit,proposed))
            }
            layoutIfNeeded()
        }
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        // Rebase before the next display transaction, including cells newly exposed
        // by a tall deletion. A reused offscreen row has no previous visible frame.
        let moves = visibleCells.compactMap { cell -> (UIView,CGFloat)? in
            guard let row = indexPath(for:cell)?.row else { return nil }
            let old = previous[row >= index ? row+1 : row]
            let delta = old.map { $0 - (cell.frame.minY-contentOffset.y) }
                ?? ((row >= index ? removedHeight : 0) + contentOffset.y-oldOffset)
            guard abs(delta)>0.5 else { return nil }
            UIView.performWithoutAnimation {
                cell.contentView.transform = CGAffineTransform(translationX:0,y:delta)
            }
            return (cell.contentView,delta)
        }
        let release = {
            UIView.animate(withDuration:0.36,delay:0.12,usingSpringWithDamping:1,initialSpringVelocity:0,
                           options:[.allowUserInteraction]) {
                for (view,delta) in moves where view.transform.ty == delta {
                    view.transform = .identity
                }
            }
        }
        if let handoff { handoff.onPresent = release } else { release() }
    }
    var nativeHomeFooter = false
    var chatting = false {
        didSet {
            layer.mask = chatting ? fade : nil
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard chatting, bounds.height > 0 else { return }
        if clockOffset > 0 {
            for case let cell as TurnCell in visibleCells { cell.reveal(clockOffset) }
        }
        if anchorLatest, !isTracking, !isDragging, !isDecelerating {
            let end = max(-adjustedContentInset.top,contentSize.height + adjustedContentInset.bottom - bounds.height)
            if abs(contentOffset.y - end) > 0.5 { contentOffset.y = end }
        }
        let top = min(0.45,contentInset.top/bounds.height)
        // Anchor the falloff to the composer, independently of keyboard height.
        let start = max(top,1-contentInset.bottom/bounds.height)
        let center = min(1,start+36/bounds.height)
        let end = min(1,center+84/bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        let clear = UIColor.clear.cgColor, ink = UIColor.black.cgColor
        // Soft edge effects supply blur. Only attenuate pixels nearest the
        // display and keyboard edges so text travels behind the glass controls.
        let middle = UIColor.black.withAlphaComponent(0.65).cgColor
        // Home uses the same native soft bottom edge as Tools. Keep only the header mask.
        if nativeHomeFooter {
            fade.colors = [clear,middle,ink]
            fade.locations = [0,top*0.54,top].map { NSNumber(value:Double($0)) }
            CATransaction.commit()
            return
        }
        let surface = UIColor.black.withAlphaComponent(0.24).cgColor
        fade.colors = [clear,middle,ink,ink,surface,clear]
        fade.locations = [0,top*0.54,top,start,center,end].map { NSNumber(value:Double($0)) }
        CATransaction.commit()
    }
}

private final class DotProgressBubble:UIView {
    private let dots = (0..<3).map { _ in UIView() }

    init(icon:String) {
        super.init(frame:.zero)
        isAccessibilityElement = true
        accessibilityLabel = L10n.string("accessibility.transcript.thinking", table: .accessibility)
        accessibilityIdentifier = "dot-progress"
        backgroundColor = TideTheme.Pigment("EDEEF2","222222").color
        let symbol = UILabel()
        symbol.text = icon
        symbol.font = .face(forTextStyle:.body)
        symbol.isHidden = icon.isEmpty
        let stack = UIStackView(arrangedSubviews:[symbol] + dots)
        stack.alignment = .center
        stack.spacing = 5
        stack.setCustomSpacing(10,after:symbol)
        install(stack)
        for light in dots {
            light.backgroundColor = .secondaryLabel
            light.layer.cornerRadius = 4.5
            light.widthAnchor.constraint(equalToConstant:9).isActive = true
            light.heightAnchor.constraint(equalToConstant:9).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo:leadingAnchor,constant:15),
            stack.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-16),
            stack.topAnchor.constraint(equalTo:topAnchor,constant:12),
            stack.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-12)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
    // A continuous corner wider than half the height draws pointed ends.
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(22,bounds.height/2)
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        for (i,dot) in dots.enumerated() {
            dot.layer.removeAnimation(forKey:"thinking")
            guard window != nil, !UIAccessibility.isReduceMotionEnabled else { continue }
            let pulse = CAKeyframeAnimation(keyPath:"opacity")
            pulse.values = [0.35,1,0.35,0.35]
            pulse.keyTimes = [0,0.25,0.55,1]
            pulse.duration = 1.1
            pulse.timeOffset = Double(2-i)*0.16
            pulse.repeatCount = .infinity
            dot.layer.add(pulse,forKey:"thinking")
        }
    }
}

/// The table can replace its cells for a delivery receipt, a token, or an
/// updated keyboard inset before the send lands. Keep the draft on a separate
/// plane and resolve its live destination by turn identity on every frame.
final class MessageFlight:UIView {
    private weak var table:TranscriptTable?
    private var id:UUID
    private var origin:CGRect
    private let startInset:UIEdgeInsets
    private let surface = MessageSurface()
    private let text = UILabel()
    private var files:[(Int,UIView,CGRect)] = []
    private var positions:[UUID:CGFloat] = [:]
    private var link:CADisplayLink?
    private var lastFrame:CFTimeInterval = 0
    private var elapsed:CFTimeInterval = 0
    private var reveal:CGFloat = 0

    init?(turn:LocalTurn,dock:GlassInput,table:TranscriptTable,host:UIView) {
        guard host.window != nil,!host.isHidden,!dock.isHidden,!UIAccessibility.isReduceMotionEnabled else { return nil }
        id = turn.id
        self.table = table
        let editor = dock.textView
        let inset = editor.textContainerInset
        startInset = UIEdgeInsets(top:inset.top-editor.contentOffset.y,left:inset.left,bottom:inset.bottom,right:inset.right)
        origin = editor.isHidden ? dock.convert(dock.bounds,to:host) : editor.convert(editor.bounds,to:host)
        super.init(frame:host.bounds)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        clipsToBounds = true
        surface.outgoing = true
        surface.departureRadius = dock.compactBot ? TideTheme.compactComposerRadius : TideTheme.expandedComposerRadius
        text.numberOfLines = 0
        text.font = editor.font
        text.text = turn.content
        text.textColor = TideTheme.bubbleInk
        TaiwanFlag.apply(to: text)
        surface.addSubview(text)
        addSubview(surface)
        for case let cell as TurnCell in table.visibleCells {
            if let key = cell.turnID { positions[key] = cell.convert(cell.bounds,to:host).minY }
        }
        // DraftTile has separate preview and remove buttons. Carry just the
        // preview, preserving the already-decoded image or filename.
        if !turn.files.isEmpty {
            func capture(_ node:UIView) {
                if let name = node.accessibilityIdentifier,name.hasPrefix("draftAttachment-"),
                   let index = Int(name.dropFirst("draftAttachment-".count)),
                   let preview = Self.photo(in:node) ?? node.snapshotView(afterScreenUpdates:false) {
                    let rect = node.convert(node.bounds,to:host)
                    preview.clipsToBounds = true
                    preview.layer.cornerCurve = .continuous
                    preview.layer.cornerRadius = node.layer.cornerRadius
                    addSubview(preview)
                    files.append((index,preview,rect))
                    return
                }
                for child in node.subviews where !child.isHidden { capture(child) }
            }
            capture(dock)
        }
        host.addSubview(self)
    }
    required init?(coder:NSCoder) { fatalError() }

    /// A picture keeps its proportions while its frame grows from a square tile.
    private static func photo(in node:UIView) -> UIView? {
        if let source = node as? UIImageView,let image = source.image,!image.isSymbolImage {
            let copy = UIImageView(image:image)
            copy.contentMode = .scaleAspectFill
            return copy
        }
        for child in node.subviews { if let found = photo(in:child) { return found } }
        return nil
    }

    // Begin moving the original Home draft while account scope is being
    // resolved. Only a successfully persisted turn can become its destination.
    func lift() {
        surface.frame = origin
        text.frame = surface.bounds.inset(by:startInset)
        surface.arrival = 0
        surface.isHidden = text.text?.isEmpty != false
        surface.clipsToBounds = true
        for (_,preview,rect) in files { preview.frame = rect }
        UIView.animate(withDuration:0.28,delay:0,usingSpringWithDamping:0.93,initialSpringVelocity:0,
                       options:[.allowUserInteraction,.beginFromCurrentState]) {
            self.surface.frame.origin.y -= 46
            for (_,preview,_) in self.files { preview.frame.origin.y -= 46 }
        }
    }

    func retarget(_ persisted:UUID) {
        id = persisted
        origin = surface.layer.presentation()?.frame ?? origin
        surface.layer.removeAllAnimations()
        files = files.map { index,preview,rect in
            let current = preview.layer.presentation()?.frame ?? rect
            preview.layer.removeAllAnimations()
            return (index,preview,current)
        }
    }

    func launch() {
        guard let table else { finish(); return }
        table.layoutIfNeeded()
        guard let target = table.visibleCells.compactMap({ $0 as? TurnCell }).first(where:{ $0.turnID == id }) else {
            finish()
            return
        }
        if let bubble = target.bubbleView as? MessageSurface {
            surface.joinedAbove = bubble.joinedAbove
            surface.joinedBelow = bubble.joinedBelow
            surface.pluginBubble = bubble.pluginBubble
            if let body = bubble.subviews.compactMap({ $0 as? UILabel }).first {
                text.attributedText = body.attributedText
            }
        } else { surface.isHidden = true }
        lastFrame = CACurrentMediaTime()
        let clock = CADisplayLink(target:self,selector:#selector(step))
        link = clock
        if let screen = window?.windowScene?.screen, screen.maximumFramesPerSecond > 60 {
            let maximum = Float(screen.maximumFramesPerSecond)
            clock.preferredFrameRateRange = .init(minimum:60,maximum:maximum,preferred:maximum)
        }
        clock.add(to:.main,forMode:.common)
        step()
    }

    func configure(_ cell:TurnCell) {
        if cell.turnID == id,superview != nil { cell.contentView.alpha = reveal }
    }

    func reconcile() {
        if link != nil { drawFlight() }
    }

    @objc private func step() {
        let now = CACurrentMediaTime()
        // A slow first layout must not consume the whole spring's travel.
        elapsed += min(1.0/30,now-lastFrame)
        lastFrame = now
        drawFlight()
    }

    private func drawFlight() {
        guard let table,window != nil,superview?.bounds.size == bounds.size,
              !UIAccessibility.isReduceMotionEnabled,!table.isDragging,!table.isDecelerating,
              elapsed < 0.38 else { finish(); return }
        let cells = table.visibleCells.compactMap { $0 as? TurnCell }
        guard let destination = cells.first(where:{ $0.turnID == id }) else { finish(); return }
        // Unit step response, 0.35s natural period and 0.84 damping ratio.
        let damping = 0.84, frequency = 2 * Double.pi / 0.35
        let q = sqrt(1-damping*damping), phase = frequency*q*elapsed
        let velocity = 2.2
        let t = CGFloat(1-exp(-damping*frequency*elapsed)*(cos(phase)+(damping-velocity/frequency)/q*sin(phase)))
        let u = min(1,t)
        reveal = min(1,max(0,(elapsed-0.21)/0.105))
        func mix(_ a:CGFloat,_ b:CGFloat) -> CGFloat { a+(b-a)*t }
        func frame(_ source:CGRect,_ view:UIView) -> CGRect {
            let end = view.convert(view.bounds,to:self)
            return CGRect(x:mix(source.minX,end.minX),y:mix(source.minY,end.minY),
                          width:mix(source.width,end.width),height:mix(source.height,end.height))
        }
        for cell in cells {
            if cell === destination { configure(cell); continue }
            guard let key = cell.turnID,let old = positions[key] else { continue }
            let delta = old-cell.convert(cell.bounds,to:self).minY
            cell.contentView.transform = CGAffineTransform(translationX:0,y:delta*(1-t))
        }
        if let bubble = destination.bubbleView, !(bubble is PhotoCluster) {
            surface.frame = frame(origin,bubble)
            let top = table.convert(CGPoint(x:0,y:table.bounds.minY+table.adjustedContentInset.top),to:self).y
            if surface.frame.minY < top {
                if mask == nil { mask = UIView(); mask?.backgroundColor = .black }
                mask?.frame = CGRect(x:0,y:top,width:bounds.width,height:max(0,bounds.height-top))
            } else if mask != nil { mask = nil }
            surface.arrival = u
            // Keep the moving fill opaque until the stationary surface is
            // painted beneath it. Two simultaneous fades dim the bubble.
            surface.alpha = min(1,max(0,(0.37-elapsed)/0.055))
            surface.setNeedsLayout()
            let body = bubble.subviews.compactMap { $0 as? UILabel }.first
            let x = mix(startInset.left,15), y = mix(startInset.top,body?.frame.minY ?? 11)
            let width = max(1,max(body?.bounds.width ?? 0,surface.bounds.width-x-mix(startInset.right,15)))
            let height = max(1,surface.bounds.height-y-mix(startInset.bottom,11))
            text.lineBreakMode = .byWordWrapping
            let fitted = text.sizeThatFits(CGSize(width:width,height:CGFloat.greatestFiniteMagnitude))
            text.frame = CGRect(x:x,y:y,width:width,height:max(height,fitted.height))
            surface.clipsToBounds = u < 0.98
        }
        for (index,preview,source) in files where destination.fileViews.indices.contains(index) {
            let card = destination.fileViews[index]
            preview.frame = frame(source,card)
            preview.layer.cornerRadius = mix(min(17,source.height/2),card is SentPhoto ? SentPhoto.radius : 21)
            preview.alpha = 1-reveal
        }
    }

    func finish() {
        link?.invalidate()
        link = nil
        guard superview != nil else { return }
        for case let cell as TurnCell in table?.visibleCells ?? [] {
            if cell.turnID == id { cell.contentView.alpha = 1 }
            else if let key = cell.turnID,positions[key] != nil { cell.contentView.transform = .identity }
        }
        removeFromSuperview()
    }
}

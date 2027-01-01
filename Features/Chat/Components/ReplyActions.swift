import MessageUI
import Photos
import UniformTypeIdentifiers
import AVFoundation
import NaturalLanguage
import SafariServices
import UIKit
import Security

/// One reader per workspace. A recycled cell doesn't own the speech session.
@MainActor final class ReplyReader: NSObject {
    private let playback = VoicePlayback()
    private var utterance: ObjectIdentifier?
    private var active: UUID?
    private var fetch: Task<Void, Never>?
    private let observers = NSHashTable<ReplyBar>.weakObjects()

    override init() {
        super.init()
        for event in [UIApplication.didEnterBackgroundNotification,AVAudioSession.interruptionNotification] {
            NotificationCenter.default.addObserver(self,selector:#selector(stop),name:event,object:nil)
        }
    }

    func observe(_ bar: ReplyBar) {
        observers.add(bar)
        bar.setSpeaking(active == bar.id)
    }

    func toggle(_ id:UUID, text:String) {
        let stopping = active == id
        stop()
        guard !stopping else { return }
        let profile = BotProfile.current
        let dna = VoiceDNA(identity:profile.character.rawValue,personality:profile.personality,genome:DotGenome(profile.dna))
        var chunks = SpokenSegments()
        let parts = chunks.take(SpeechFrontend.sanitize(text),final:true)
        guard !parts.isEmpty else { return }
        guard ModelStore.shared.isInstalled([.speech]) else {
            // The first reply waits for the voice. Tapping again stops it and keeps what arrived.
            active = id
            observers.allObjects.forEach { $0.setSpeaking($0.id == id) }
            fetch = Task { [weak self] in
                let ready = (try? await ModelStore.shared.install([.speech])) != nil
                guard let self, !Task.isCancelled, active == id else { return }
                stop()
                if ready { toggle(id, text: text) }
            }
            return
        }
        playback.onEnd = { [weak self] identity in
            guard let self, utterance == identity else { return }
            active = nil
            utterance = nil
            observers.allObjects.forEach { $0.setSpeaking(false) }
        }
        active = id
        observers.allObjects.forEach { $0.setSpeaking($0.id == id) }
        var context = SpeechContext(intent: .reading, identity: profile.character.rawValue)
        for (index, part) in parts.enumerated() {
            context.finalPhrase = index == parts.count - 1
            let line = AVSpeechUtterance(string:part)
            let language = VoiceLanguages.language(part,fallback:AVSpeechSynthesisVoice.currentLanguageCode())
            utterance = ObjectIdentifier(line)
            playback.append(.init(line:line,language:language,dna:dna,speed:1,context:context))
        }
    }

    @objc func stop() {
        guard active != nil else { return }
        active = nil
        utterance = nil
        fetch?.cancel()
        playback.cancel()
        observers.allObjects.forEach { $0.setSpeaking(false) }
    }


}

private final class ReplyToolButton: PressFeedbackButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -5, dy: -6).contains(point)
    }

    override func setImage(_ image: UIImage?, for state: UIControl.State) {
        guard let image else { super.setImage(nil,for:state); return }
        let ratio = 14.5 / max(image.size.width,image.size.height)
        let size = CGSize(width:image.size.width*ratio,height:image.size.height*ratio)
        let scaled = UIGraphicsImageRenderer(size:size).image { _ in
            image.draw(in:CGRect(origin:.zero,size:size))
        }
        super.setImage(scaled.withRenderingMode(.alwaysTemplate),for:state)
    }
}

final class ReplyBar: UIStackView {
    let id: UUID
    private let readerButton:PressFeedbackButton

    let compact:Bool
    init(_ turn:LocalTurn, actions:[PaletteItem], reader:ReplyReader, compact:Bool = false) {
        self.compact = compact
        func tool() -> PressFeedbackButton { ReplyToolButton(type:.custom) }
        readerButton = tool()
        id = turn.id
        super.init(frame:.zero)
        axis = .horizontal
        alignment = .center
        spacing = 0
        let copy = tool()
        let share = tool()
        let more = tool()
        for (button,symbol,title,identifier) in [
            (copy,"doc.on.doc","Copy reply","replyCopy"),
            (readerButton,"speaker.wave.2","Read aloud","replySpeak"),
            (share,"square.and.arrow.up","Share reply","replyShare"),
            (more,"ellipsis","Reply options","replyMore")
        ] {
            // Compact 14.5pt glyphs in a tight 28pt cluster; point(inside:) keeps comfortable hit targets.
            button.setImage(MessageGlyph.image(symbol),for:.normal)
            button.tintColor = TideTheme.glyph.color
            button.accessibilityLabel = L10n.string(title, table: .common)
            button.accessibilityIdentifier = identifier
            addArrangedSubview(button)
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant:28),
                button.heightAnchor.constraint(equalToConstant:34)])
        }
        func action(_ title:String) -> PaletteItem? { actions.first { $0.title == L10n.string(title, table: .common) } }
        copy.addAction(UIAction { [weak copy] _ in
            action("Copy")?.perform()
            copy?.confirmCopy(reset:"doc.on.doc")
        },for:.touchUpInside)
        share.addAction(UIAction { _ in
            TouchFeedback.shared.play(.expand)
            action("Share")?.perform()
        },for:.touchUpInside)
        readerButton.addAction(UIAction { _ in
            TouchFeedback.shared.play(.detent)
            action("Read aloud")?.perform()
        },for:.touchUpInside)
        reader.observe(self)

        func command(_ key:String,_ title:String,_ symbol:String) -> UIAction? {
            guard let item = action(key) else { return nil }
            return UIAction(title:L10n.string(title, table: .common),image:MessageGlyph.image(symbol)) { _ in item.perform() }
        }
        let branch = command("Branch","Branch in new chat","arrow.triangle.branch")
        let retry = command("Regenerate","Retry","arrow.triangle.2.circlepath")
        let search = command("Search the web","Search the web","globe")
        let others = actions.first { $0.title == aiText("Ask other models") }.map { item in UIAction(title:item.title,image:MessageGlyph.image("person.2")) { _ in item.perform() } }
        let bookmark = turn.bookmarked ? "Remove bookmark" : "Bookmark"
        let quote = command("Quote","Quote","text.quote")
        let save = command(bookmark,bookmark,turn.bookmarked ? "bookmark.slash" : "bookmark")
        let time = turn.at.map {
            Date(timeIntervalSince1970:Double($0)/1000).formatted(date:.abbreviated,time:.shortened)
        } ?? ""
        let groups = [[branch],[retry,others,search],[quote,save]].compactMap { group -> UIMenu? in
            let children = group.compactMap { $0 }
            return children.isEmpty ? nil : UIMenu(options:.displayInline,children:children)
        }
        more.menu = UIMenu(title:compact ? "" : time,children:groups)
        more.showsMenuAsPrimaryAction = true
    }

    required init(coder:NSCoder) { fatalError() }

    func setSpeaking(_ active:Bool) {
        readerButton.setImage(MessageGlyph.image(active ? "stop.circle.fill" : "speaker.wave.2"),for:.normal)
        readerButton.tintColor = active ? TideTheme.controlAccent.color : TideTheme.glyph.color
        readerButton.accessibilityLabel = L10n.string(active ? "Stop reading" : "Read aloud", table: .common)
    }
}

private extension PressFeedbackButton {
    func confirmCopy(reset:String) {
        TouchFeedback.shared.play(.confirm)
        UIAccessibility.post(notification:.announcement,argument:L10n.string("chat.reply_actions.copied", table: .chat))
        let config = (configuration?.image ?? image(for:.normal))?.configuration
        func updateIcon(_ button:UIButton,_ symbol:String) {
            let next = button is ShareActionButton ? ShareGlyph.image(symbol) : UIImage(icon:symbol,withConfiguration:config)
            if button.configuration != nil { button.configuration?.image = next }
            else { button.setImage(MessageGlyph.image(symbol),for:.normal) }
        }
        updateIcon(self,"checkmark")
        DispatchQueue.main.asyncAfter(deadline:.now() + 1.2) { [weak self] in
            if let self { updateIcon(self,reset) }
        }
    }
}

extension NativeWorkspace {
    func shareReply(_ text:String,conversation:Bool = false) {
        guard presentedViewController == nil else { return }
        replyReader.stop()
        view.endEditing(true)
        present(ReplyShareController(text:text,api:temporary || thread?.locked == true ? nil : api,conversation:conversation),animated:true)
    }

    static func replySearchURL(_ query:String) -> URL? {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty else { return nil }
        var url = URLComponents()
        url.scheme = "https"
        url.host = "duckduckgo.com"
        url.path = "/"
        url.queryItems = [URLQueryItem(name:"q",value:term)]
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        return url.url
    }

    func searchReply(_ turn:LocalTurn) {
        let form = ActionPalette("Search the web",detail:L10n.string("chat.reply_actions.review_the_words_you_want", table: .chat))
        let field = form.field("Search terms",value:turn.previewLine)
        field.autocorrectionType = .yes
        field.clearButtonMode = .whileEditing
        form.canSubmit = { Self.replySearchURL($0.first ?? "") != nil }
        form.show(in:self,submit:"Search") { [weak self] values in
            guard let self, let url = Self.replySearchURL(values.first ?? ""), presentedViewController == nil else { return }
            present(SFSafariViewController(url:url),animated:true)
        }
    }
}

/// Render the same bounded-size artwork for preview, pasteboard and share.
/// Full text is always available separately, even for multi-page replies.
enum ReplyCardStyle: String, CaseIterable {
    case clouds = "Clouds", meadow = "Meadow", twilight = "Twilight"

    private var colors:[UInt32] {
        switch self {
        case .clouds: return [0x7BB9DA,0xEBF4FE,0xB3DBF7,0xECE4FF,0x4A93BD]
        case .meadow: return [0x9CBA55,0xA3D8F0,0xF77F9F,0xFED85B,0xFFEBE4]
        case .twilight: return [0x3C497A,0xC77E96,0xF7B283,0x533978,0x7894BA]
        }
    }
    @MainActor func image(_ text:String,photo:UIImage? = nil) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        let size = CGSize(width:372,height:272)
        let tones = colors.map { code in
            UIColor(red:CGFloat(code >> 16)/255,green:CGFloat((code >> 8) & 255)/255,blue:CGFloat(code & 255)/255,alpha:1)
        }
        return UIGraphicsImageRenderer(size:size,format:format).image { renderer in
            let context = renderer.cgContext
            tones[0].setFill()
            renderer.fill(CGRect(origin:.zero,size:size))
            func glow(_ tone:UIColor,_ x:CGFloat,_ y:CGFloat,_ radius:CGFloat) {
                let colors = [tone.cgColor,tone.withAlphaComponent(0).cgColor] as CFArray
                guard let gradient = CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:colors,locations:[0,1]) else { return }
                let center = CGPoint(x:x,y:y)
                context.drawRadialGradient(gradient,startCenter:center,startRadius:0,endCenter:center,endRadius:radius,options:[])
            }
            glow(tones[1],112,-10,188)
            glow(tones[2],360,52,190)
            glow(tones[2],311,250,180)
            glow(tones[3],96,233,118)
            glow(tones[3],-15,141,86)
            glow(tones[4],218,12,77)
            glow(tones[4],370,179,104)
            context.saveGState()
            context.setShadow(offset:CGSize(width:0,height:7),blur:30,color:UIColor.black.withAlphaComponent(0.1).cgColor)
            if let photo {
                let scale = min(292/max(1,photo.size.width),208/max(1,photo.size.height))
                let w = photo.size.width*scale, h = photo.size.height*scale
                let frame = CGRect(x:(372-w)/2,y:(272-h)/2,width:w,height:h)
                let radius = min(18,min(w,h)*0.1)
                UIColor.white.setFill()
                UIBezierPath(roundedRect:frame.insetBy(dx:-3,dy:-3),cornerRadius:radius+3).fill()
                context.restoreGState()
                UIBezierPath(roundedRect:frame,cornerRadius:radius).addClip()
                photo.draw(in:frame)
                return
            }
            UIColor.white.setFill()
            UIBezierPath(roundedRect:CGRect(x:50,y:42,width:272,height:188),cornerRadius:24).fill()
            context.restoreGState()

            let sample = String(text.prefix(650)).replacingOccurrences(of:"\n\nVeloxity\n",with:"\n\n").replacingOccurrences(of:"\n\nYou\n",with:"\n\n")
            let plain = String(MessageMarkdown.render(sample, cacheable:false).characters)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 2
            // Let text wrap before measuring it. Only truncate when the smallest
            // type size still overflows the allotted excerpt area.
            paragraph.lineBreakMode = .byWordWrapping
            let rect = CGRect(x:68,y:58,width:236,height:128)
            let value = plain.trimmingCharacters(in:.whitespacesAndNewlines) as NSString
            let options: NSStringDrawingOptions = [.usesLineFragmentOrigin,.usesFontLeading]
            let sizes: [CGFloat] = [22,19,17,15.5]
            for size in sizes {
                let attrs:[NSAttributedString.Key:Any] = [
                    .font:UIFont.face(ofSize:size,weight:size >= 19 ? .medium : .regular),
                    .foregroundColor:UIColor(white:0.08,alpha:1),.paragraphStyle:paragraph]
                let measure = CGSize(width:rect.width,height:.greatestFiniteMagnitude)
                let copy = NSAttributedString(string:value as String, attributes:attrs)
                let rendered = TaiwanFlag.render(copy,font: .face(ofSize:size))
                let height = ceil(rendered.boundingRect(with:measure,options:options,context:nil).height)
                guard height <= rect.height || size == sizes.last else { continue }
                let inset = max(0,floor((rect.height - height)/2))
                let area = CGRect(x:rect.minX,y:rect.minY + inset,width:rect.width,height:rect.height - inset)
                rendered.draw(with:area,options:options.union(.truncatesLastVisibleLine),context:nil)
                if height > rect.height {
                    let colors = [UIColor.white.withAlphaComponent(0).cgColor,UIColor.white.cgColor] as CFArray
                    if let fade = CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:colors,locations:[0,1]) {
                        context.saveGState()
                        context.clip(to:rect)
                        context.drawLinearGradient(fade,start:CGPoint(x:0,y:147),end:CGPoint(x:0,y:186),options:[])
                        context.restoreGState()
                    }
                }
                break
            }
            ("Veloxity" as NSString).draw(at:CGPoint(x:68,y:201),withAttributes:[.font:UIFont.face(ofSize:11,weight:.bold),.foregroundColor:UIColor.black])
            UIImage(icon:"waveform",withConfiguration:UIImage.SymbolConfiguration(pointSize:12,weight:.semibold))?
                .withTintColor(.black,renderingMode:.alwaysOriginal).draw(in:CGRect(x:289,y:200,width:15,height:15))
        }
    }
}

private final class ShareActionButton: PressFeedbackButton {}

/// A shared 28 pt grid keeps the silhouettes centered when switching from
/// photo exports to conversation actions. The rear plane is translucent.
@MainActor private enum ShareGlyph {
    static func image(_ symbol:String) -> UIImage? {
        let standard = UIImage.SymbolConfiguration(pointSize:21,weight:.semibold)
        guard ["doc.on.doc","square.and.arrow.down","folder","ellipsis","photo.on.rectangle","square.and.arrow.up"].contains(symbol) else {
            return UIImage(icon:symbol,withConfiguration:standard)
        }
        return UIGraphicsImageRenderer(size:CGSize(width:28,height:28)).image { context in
            let pen = context.cgContext
            pen.setLineWidth(2)
            pen.setLineJoin(.round)
            pen.setLineCap(.round)
            func line(_ points:CGPoint...) {
                pen.addLines(between:points)
                pen.strokePath()
            }
            func plate(_ rect:CGRect,_ opacity:CGFloat) {
                pen.setFillColor(UIColor.black.withAlphaComponent(opacity).cgColor)
                pen.addPath(UIBezierPath(roundedRect:rect,cornerRadius:3.5).cgPath)
                pen.fillPath()
            }
            switch symbol {
            case "doc.on.doc","photo.on.rectangle":
                let portrait = symbol == "doc.on.doc"
                let front = portrait ? CGRect(x:9,y:8,width:15,height:18) : CGRect(x:6,y:9,width:20,height:15)
                plate(front.offsetBy(dx:portrait ? -5 : -4,dy:-5),0.46)
                plate(front,1)
                pen.setBlendMode(.clear)
                if portrait {
                    line(.init(x:13,y:14),.init(x:20,y:14))
                    line(.init(x:13,y:18),.init(x:17,y:18))
                } else {
                    pen.fillEllipse(in:CGRect(x:10,y:12,width:3,height:3))
                    line(.init(x:10,y:20),.init(x:14,y:17),.init(x:16,y:19),.init(x:20,y:15),.init(x:23,y:18))
                }
            case "square.and.arrow.down","square.and.arrow.up":
                let save = symbol == "square.and.arrow.down"
                pen.setLineWidth(2.4)
                let tray = UIBezierPath()
                tray.move(to:.init(x:3,y:15))
                tray.addLine(to:.init(x:3,y:21))
                tray.addQuadCurve(to:.init(x:7,y:25),controlPoint:.init(x:3,y:25))
                tray.addLine(to:.init(x:21,y:25))
                tray.addQuadCurve(to:.init(x:25,y:21),controlPoint:.init(x:25,y:25))
                tray.addLine(to:.init(x:25,y:15))
                pen.setAlpha(0.56)
                pen.addPath(tray.cgPath)
                pen.strokePath()
                pen.setAlpha(1)
                line(.init(x:14,y:3),.init(x:14,y:18))
                let wing:CGFloat = save ? 12 : 9
                line(.init(x:8.5,y:wing),.init(x:14,y:save ? 18 : 3),.init(x:19.5,y:wing))
            case "folder":
                let folder = UIBezierPath(roundedRect:CGRect(x:2,y:7,width:24,height:16),cornerRadius:3)
                folder.append(UIBezierPath(roundedRect:CGRect(x:2,y:4,width:11,height:10),cornerRadius:3))
                UIColor.black.withAlphaComponent(0.55).setFill()
                folder.fill()
                pen.setBlendMode(.clear)
                pen.fill(CGRect(x:2,y:10,width:24,height:13))
                pen.setBlendMode(.normal)
                plate(CGRect(x:2,y:12,width:24,height:12),1)
            default:
                for x in [5,14,23] { pen.fillEllipse(in:CGRect(x:CGFloat(x)-2.4,y:11.6,width:4.8,height:4.8)) }
            }
        }.withRenderingMode(.alwaysTemplate)
    }
}

final class ReplyShareController: UIViewController, UIScrollViewDelegate, MFMessageComposeViewControllerDelegate, UIDocumentPickerDelegate {
    struct Picture {
        let preview: UIImage
        let file: DraftFile
        var type: UTType { UTType(mimeType:file.mime) ?? UTType(filenameExtension:(file.name as NSString).pathExtension) ?? .image }
    }
    private var files = [URL]()
    private var cleanupURL: URL?
    private var localText = false
    private let picture: Picture?

    convenience init(files: [URL], cleanupURL: URL? = nil) {
        self.init(text: files.map(\.lastPathComponent).joined(separator: "\n"))
        self.files = files
        self.cleanupURL = cleanupURL
    }

    convenience init(localText: String) {
        self.init(text: localText)
        self.localText = true
    }
    private var exportFolder: URL?
    private var savingPhoto = false
    private let actionsScroll = UIScrollView()
    let text:String
    private let gallery = UIScrollView()
    private let dots = UIPageControl()
    private let cards = UIStackView()
    private let actions = UIStackView()
    private let content = UIStackView()
    private var current = 1
    private var lastWidth:CGFloat = 0

    private let api:ChatAPI?
    private let conversation:Bool
    private var tokens = [Int:String]()
    private var publishing=false
    private var revokeButton:UIButton?
    private let notice = label("",.meta,color:TideTheme.reply)
    convenience init(picture: Picture) {
        self.init(text:"",picture:picture)
        overrideUserInterfaceStyle = .dark
        current = 0
    }
    init(text:String,api:ChatAPI? = nil,conversation:Bool = false,picture:Picture? = nil) {
        self.picture=picture
        self.api=picture == nil ? api : nil
        self.conversation=conversation
        self.text = text
        super.init(nibName:nil,bundle:nil)
        modalPresentationStyle = .pageSheet
        preferredContentSize = CGSize(width:464,height:580)
        if let sheet = sheetPresentationController {
            sheet.prefersPageSizing = false
            sheet.widthFollowsPreferredContentSizeWhenEdgeAttached = true
            sheet.prefersGrabberVisible = true
            sheet.detents = [.custom(identifier:.init("reply")) { [weak self] context in
                guard let self else { return nil }
                if traitCollection.preferredContentSizeCategory.isAccessibilityCategory { return context.maximumDetentValue }
                let width = min(440,max(300,viewIfLoaded?.bounds.width ?? 390))
                return min(context.maximumDetentValue,(revokeButton?.superview == nil ? 264 : 322) + (width - 32) * 272/372)
            },.large()]
        }
    }
    required init?(coder:NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Let the presentation controller own the outer glass contour,
        // including the concentric lower corners on a floating phone sheet.
        if #available(iOS 26,*), !UIAccessibility.isReduceTransparencyEnabled {
            view.backgroundColor = UIColor { traits in
                traits.userInterfaceStyle == .dark ? UIColor(white:0.087,alpha:0.89) : UIColor(white:1,alpha:0.91)
            }
        } else {
            view.backgroundColor = .secondarySystemGroupedBackground
        }
        let scroll = UIScrollView()
        view.install(scroll)
        scroll.pinEdges(to:view)
        content.axis = .vertical
        content.spacing = 6
        scroll.install(content)
        let fill = content.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor,constant:-32)
        fill.priority = .init(999)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo:scroll.contentLayoutGuide.topAnchor,constant:14),
            content.bottomAnchor.constraint(equalTo:scroll.contentLayoutGuide.bottomAnchor,constant:-18),
            content.centerXAnchor.constraint(equalTo:scroll.frameLayoutGuide.centerXAnchor),
            fill,content.widthAnchor.constraint(lessThanOrEqualToConstant:412),
            scroll.contentLayoutGuide.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor)
        ])
        let heading = label(localText || !files.isEmpty ? "Share" : picture != nil ? L10n.string("chat.reply_actions.share_image", table: .chat) : conversation ? "Share conversation" : "Share reply",.list)
        heading.font = .face(forTextStyle:.headline)
        heading.textAlignment = .center
        heading.accessibilityTraits = .header
        let titleRow = UIView()
        titleRow.install(heading)
        content.addArrangedSubview(titleRow)
        let detail = notice
        detail.text = api == nil
            ? L10n.string("chat.share.choose_card_or_text", table: .chat, defaultValue: "Choose a card or share the full text.")
            : (conversation
               ? L10n.string("chat.share.link_conversation", table: .chat, defaultValue: "Anyone with the link can read the entire chat text for 7 days.")
               : L10n.string("chat.share.link_message", table: .chat, defaultValue: "Anyone with the link can read this message for 7 days."))
        if let picture { detail.text = L10n.string("chat.reply_actions.original", table: .chat) + " · " + picture.file.detail }
        if !files.isEmpty { detail.text = L10n.string("chat.share.original_files", table: .chat) }
        detail.textAlignment = .center
        content.addArrangedSubview(detail)
        content.setCustomSpacing(20,after:detail)
        let close = GlyphButton("xmark","Close") { [weak self] in self?.dismiss(animated:true) }
        close.accessibilityIdentifier = "closeReplyShare"
        titleRow.install(close)
        NSLayoutConstraint.activate([
            close.trailingAnchor.constraint(equalTo:titleRow.trailingAnchor),
            close.centerYAnchor.constraint(equalTo:titleRow.centerYAnchor),
            heading.centerXAnchor.constraint(equalTo:titleRow.centerXAnchor),
            heading.trailingAnchor.constraint(equalTo:close.leadingAnchor,constant:-4),
            heading.centerYAnchor.constraint(equalTo:titleRow.centerYAnchor),
            titleRow.heightAnchor.constraint(greaterThanOrEqualTo:heading.heightAnchor),
            titleRow.heightAnchor.constraint(greaterThanOrEqualTo:close.heightAnchor)
        ])
        let snug = titleRow.heightAnchor.constraint(equalTo:close.heightAnchor)
        snug.priority = .defaultLow
        snug.isActive = true
        content.setCustomSpacing(0,after:titleRow)
        gallery.accessibilityIdentifier = "replyCards"
        gallery.delegate = self
        gallery.isPagingEnabled = true
        gallery.showsHorizontalScrollIndicator = false
        gallery.layer.cornerCurve = .continuous
        gallery.layer.cornerRadius = 24
        gallery.clipsToBounds = true
        content.addArrangedSubview(gallery)
        gallery.heightAnchor.constraint(equalTo:gallery.widthAnchor,multiplier:272/372).isActive = true
        gallery.install(cards)
        NSLayoutConstraint.activate([
            cards.leadingAnchor.constraint(equalTo:gallery.contentLayoutGuide.leadingAnchor),
            cards.trailingAnchor.constraint(equalTo:gallery.contentLayoutGuide.trailingAnchor),
            cards.topAnchor.constraint(equalTo:gallery.contentLayoutGuide.topAnchor),
            cards.bottomAnchor.constraint(equalTo:gallery.contentLayoutGuide.bottomAnchor),
            cards.heightAnchor.constraint(equalTo:gallery.frameLayoutGuide.heightAnchor)
        ])
        for style in ReplyCardStyle.allCases {
            let original = picture != nil && style == .clouds
            let image = UIImageView(image: original ? picture?.preview : style.image(text,photo:picture?.preview))
            if original { image.backgroundColor = .black.withAlphaComponent(0.38) }
            image.contentMode = .scaleAspectFit
            image.isAccessibilityElement = true
            image.accessibilityLabel = original ? L10n.string("accessibility.reply_actions.original", table: .accessibility) : L10n.string(style.rawValue, table: .common) + ", " + String(text.prefix(160))
            cards.addArrangedSubview(image)
            image.widthAnchor.constraint(equalTo:gallery.frameLayoutGuide.widthAnchor).isActive = true
        }
        dots.numberOfPages = cards.arrangedSubviews.count
        dots.currentPage = current
        dots.accessibilityLabel = L10n.string("accessibility.reply_actions.card_background", table: .accessibility)
        dots.currentPageIndicatorTintColor = TideTheme.ink.color
        dots.pageIndicatorTintColor = TideTheme.ink.color.withAlphaComponent(0.23)
        dots.heightAnchor.constraint(equalToConstant:44).isActive = true
        dots.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            current = dots.currentPage
            updatePhotoCaption()
            showCard(animated:!UIAccessibility.isReduceMotionEnabled)
        },for:.valueChanged)
        content.addArrangedSubview(dots)
        content.addArrangedSubview(actionsScroll)
        // A pressed glass action expands beyond its layout bounds. Leave
        // room for the lens even at the first and last horizontal positions.
        actionsScroll.clipsToBounds = false
        actionsScroll.showsHorizontalScrollIndicator = false
        actionsScroll.alwaysBounceVertical = false
        actionsScroll.install(actions)
        actions.pinEdges(to:actionsScroll)
        actions.heightAnchor.constraint(equalTo:actionsScroll.frameLayoutGuide.heightAnchor).isActive = true
        actions.widthAnchor.constraint(greaterThanOrEqualTo:actionsScroll.frameLayoutGuide.widthAnchor).isActive = true
        actions.spacing = 12
        actions.distribution = .fillEqually
        var choices = [
            ("Share card","square.and.arrow.up","replyShareCard"),
            ("Copy card","photo.on.rectangle","replyCopyCard"),
            ("Share text","text.quote","replyShareText"),
            ("Copy text","doc.on.doc","replyCopyText")
        ]
        if api != nil { choices.insert((L10n.string("chat.reply_actions.copy_link", table: .chat),"link","replyCopyLink"),at:0) }
        if picture != nil {
            choices = [(L10n.string("chat.reply_actions.copy", table: .chat),"doc.on.doc","photo.copy"),
                       (L10n.string("chat.reply_actions.save", table: .chat),"square.and.arrow.down","photo.save"),
                       (L10n.string("chat.reply_actions.files", table: .chat),"folder","photo.files"),
                       (L10n.string("chat.reply_actions.more", table: .chat),"ellipsis","photo.more")]
            if MFMessageComposeViewController.canSendText() && MFMessageComposeViewController.canSendAttachments() {
                choices.insert((L10n.string("chat.reply_actions.messages", table: .chat),"message","photo.messages"),at:2)
            }
        }
        if !files.isEmpty {
            choices = [("Share","square.and.arrow.up","file.share"),
                       (L10n.string("chat.reply_actions.files", table:.chat),"folder","file.save"),
                       ("Share card","photo.on.rectangle","replyShareCard"),
                       ("Copy card","doc.on.doc","replyCopyCard")]
        }
        for (title,symbol,identifier) in choices {
            let button = ShareActionButton(type:.custom)
            var style = UIButton.Configuration.tideGlass()
            style.image = ShareGlyph.image(symbol)
            style.baseForegroundColor = TideTheme.ink.color
            style.cornerStyle = .capsule
            style.contentInsets = .zero
            button.configuration = style
            button.accessibilityIdentifier = identifier
            button.accessibilityLabel = L10n.string(title, table: .common)
            let caption = label(title,.meta)
            caption.isAccessibilityElement = false
            caption.textAlignment = .center
            caption.lineBreakMode = .byWordWrapping
            caption.setContentCompressionResistancePriority(.required,for:.vertical)
            let column = UIStackView(arrangedSubviews:[button,caption])
            column.spacing = 8
            column.alignment = .center
            column.axis = .vertical
            actions.addArrangedSubview(column)
            NSLayoutConstraint.activate([button.heightAnchor.constraint(equalToConstant:62),
                button.widthAnchor.constraint(equalToConstant:62)])
            button.addAction(UIAction { [weak self,weak button] _ in
                guard let self,let button else { return }
                syncPage()
                let index = current
                guard let image = (cards.arrangedSubviews[index] as? UIImageView)?.image else { return }
                if let picture {
                    performPhotoAction(identifier,index:index,source:picture,image:image,from:button)
                    return
                }
                switch identifier {
                case "file.share": send(files,from:button)
                case "file.save":
                    present(UIDocumentPickerViewController(forExporting:files,asCopy:true),animated:true)
                case "replyCopyLink": publish(from:button,page:index)
                case "replyCopyCard": UIPasteboard.general.image = image; button.confirmCopy(reset:symbol)
                case "replyCopyText": UIPasteboard.general.string = text; button.confirmCopy(reset:symbol)
                case "replyShareCard": send([image],from:button)
                default: send([text],from:button)
                }
            },for:.touchUpInside)
        }
        adjustType()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller:ReplyShareController,_:UITraitCollection) in
            controller.adjustType()
        }
    }

    private func adjustType() {
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        actions.axis = large ? .vertical : .horizontal
        actions.spacing = large ? 14 : 12
        actions.alignment = large ? .fill : .top
        for case let stack as UIStackView in actions.arrangedSubviews {
            stack.axis = large ? .horizontal : .vertical
            guard let button = stack.arrangedSubviews.first as? UIButton,
                  let caption = stack.arrangedSubviews.last as? UILabel else { continue }
            let split = !large && traitCollection.preferredContentSizeCategory >= .extraExtraLarge
            caption.text = split ? button.accessibilityLabel?.replacingOccurrences(of:" ",with:"\n") : button.accessibilityLabel
        }
        sheetPresentationController?.invalidateDetents()
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if gallery.bounds.width > 0, abs(gallery.bounds.width-lastWidth) > 0.5 {
            lastWidth = gallery.bounds.width
            if !gallery.isDragging && !gallery.isDecelerating { showCard(animated:false) }
        }
    }
    private func showCard(animated:Bool) {
        gallery.setContentOffset(CGPoint(x:CGFloat(current)*gallery.bounds.width,y:0),animated:animated)
    }
    func scrollViewDidScroll(_ scrollView:UIScrollView) {
        guard scrollView === gallery else { return }
        syncPage()
    }
    func scrollViewDidEndDecelerating(_ scrollView:UIScrollView) { syncPage() }
    func scrollViewDidEndScrollingAnimation(_ scrollView:UIScrollView) { syncPage() }
    private func syncPage() {
        // The sheet can finish resizing after the gallery laid out. Read the
        // visible page directly, including on export, regardless of that width.
        guard gallery.bounds.width > 0 else { return }
        let index = Int((gallery.contentOffset.x/gallery.bounds.width).rounded())
        guard cards.arrangedSubviews.indices.contains(index), index != current else { return }
        current = index
        dots.currentPage = index
        updatePhotoCaption()
        if gallery.isDragging {
            let gesture = gallery.panGestureRecognizer
            TouchFeedback.shared.play(.detent, velocity: gesture.velocity(in:gallery).x, distance:gesture.translation(in:gallery).x)
        }
    }
    private func updatePhotoCaption() {
        guard let picture else { return }
        notice.text = current == 0 ? L10n.string("chat.reply_actions.original", table: .chat) + " · " + picture.file.detail :
            L10n.string(ReplyCardStyle.allCases[current].rawValue, table: .common) + " · PNG"
    }

    private func performPhotoAction(_ id:String,index:Int,source:Picture,image:UIImage,from button:PressFeedbackButton) {
        guard presentedViewController == nil, !savingPhoto else { return }
        let error = L10n.string("chat.reply_actions.couldn_t_prepare_this_image", table: .chat)
        // The displayed original can be downsampled. Only framed copies use
        // rendered pixels. Preserve HEIC, transparency and export quality.
        let type = index == 0 ? source.type : UTType.png
        let name = "Veloxity." + (type.preferredFilenameExtension ?? "img")
        guard let bytes = index == 0 ? source.file.bytes : image.pngData() else { notice.text = error; return }
        switch id {
        case "photo.copy":
            UIPasteboard.general.setData(bytes,forPasteboardType:type.identifier)
            button.confirmCopy(reset:"doc.on.doc")
        case "photo.save":
            savingPhoto = true
            button.configuration?.showsActivityIndicator = true
            Task { [weak self,weak button] in
                guard let self else { return }
                defer { savingPhoto = false; button?.configuration?.showsActivityIndicator = false }
                let status = await PHPhotoLibrary.requestAuthorization(for:.addOnly)
                guard status == .authorized || status == .limited else {
                    notice.text = L10n.string("chat.reply_actions.allow_photos_access_to_save", table: .chat)
                    return
                }
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        let options = PHAssetResourceCreationOptions()
                        options.originalFilename = name
                        PHAssetCreationRequest.forAsset().addResource(with:.photo,data:bytes,options:options)
                    }
                    notice.text = L10n.string("chat.reply_actions.saved_to_photos", table: .chat)
                    TouchFeedback.shared.play(.confirm)
                } catch { notice.text = error.localizedDescription }
            }
        case "photo.messages":
            let message = MFMessageComposeViewController()
            message.messageComposeDelegate = self
            guard message.addAttachmentData(bytes,typeIdentifier:type.identifier,filename:name) else { notice.text = error; return }
            present(message,animated:true)
        case "photo.files","photo.more":
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
            let file = folder.appendingPathComponent(name)
            do {
                clearExport()
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                exportFolder = folder
                try bytes.write(to:file,options:[.atomic,.completeFileProtection])
                if id == "photo.files" {
                    let picker = UIDocumentPickerViewController(forExporting:[file],asCopy:true)
                    picker.delegate = self
                    present(picker,animated:true)
                } else {
                    let sheet = UIActivityViewController(activityItems:[file],applicationActivities:nil)
                    sheet.popoverPresentationController?.sourceView = button
                    sheet.popoverPresentationController?.sourceRect = button.bounds
                    sheet.completionWithItemsHandler = { [weak self] _,_,_,_ in self?.clearExport() }
                    present(sheet,animated:true)
                }
            } catch { clearExport(); notice.text = error.localizedDescription }
        default: break
        }
    }
    private func clearExport() {
        if let exportFolder { try? FileManager.default.removeItem(at:exportFolder) }
        exportFolder = nil
    }
    deinit {
        if let exportFolder { try? FileManager.default.removeItem(at:exportFolder) }
        if let cleanupURL { try? FileManager.default.removeItem(at:cleanupURL) }
    }
    func documentPickerWasCancelled(_ controller:UIDocumentPickerViewController) { clearExport() }
    func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]) { clearExport() }
    func messageComposeViewController(_ controller:MFMessageComposeViewController,didFinishWith result:MessageComposeResult) {
        controller.dismiss(animated:true)
        if result == .failed { notice.text = L10n.string("chat.reply_actions.couldn_t_send_the_image", table: .chat) }
    }

    private func publish(from button:PressFeedbackButton,page:Int) {
        guard !publishing,let api else { return }
        if tokens[page] == nil {
            var bytes=[UInt8](repeating:0,count:32)
            guard SecRandomCopyBytes(kSecRandomDefault,bytes.count,&bytes)==errSecSuccess else {
                notice.text=L10n.string("chat.reply_actions.try_again", table: .chat);return
            }
            tokens[page]=bytes.map {String(format:"%02x",$0)}.joined()
        }
        guard let token=tokens[page],let url=URL(string:"/share#"+token,relativeTo:Service.dash)?.absoluteURL else { return }
        publishing=true
        button.configuration?.showsActivityIndicator=true
        Task { [self] in
            defer { publishing=false;button.configuration?.showsActivityIndicator=false }
            do {
                let value = try await api.json("shares","POST",["key":token,"text":text,"style":ReplyCardStyle.allCases[page].rawValue])
                guard view.window != nil,let id=value["id"] as? String else { return }
                UIPasteboard.general.setItems([["public.utf8-plain-text":url.absoluteString]],options:[.expirationDate:Date().addingTimeInterval(900)])
                button.confirmCopy(reset:"link")
                notice.text=L10n.string("chat.reply_actions.link_copied_anyone_with_it", table: .chat)
                revokeButton?.removeFromSuperview()
                var style=UIButton.Configuration.plain().typed
                style.title=L10n.string("chat.reply_actions.revoke_link", table: .chat)
                style.image=UIImage(icon:"link.badge.minus") ?? UIImage(icon:"link")
                style.imagePadding=8
                style.baseForegroundColor = .systemRed
                let revoke=UIButton(configuration:style,primaryAction:UIAction { [weak self] _ in
                    guard let self else {return}
                    Task {
                        do {
                            _ = try await api.json("shares/"+id,"DELETE")
                            self.tokens[page]=nil
                            self.notice.text=L10n.string("chat.reply_actions.link_revoked", table: .chat)
                            self.revokeButton?.removeFromSuperview()
                            self.sheetPresentationController?.animateChanges { self.sheetPresentationController?.invalidateDetents() }
                        } catch {self.notice.text=error.localizedDescription}
                    }
                })
                revokeButton=revoke
                content.addArrangedSubview(revoke)
                sheetPresentationController?.animateChanges { sheetPresentationController?.invalidateDetents() }
            } catch {notice.text=error.localizedDescription}
        }
    }

    private func send(_ items:[Any],from button:UIButton) {
        guard presentedViewController == nil else { return }
        let sheet = UIActivityViewController(activityItems:items,applicationActivities:nil)
        sheet.popoverPresentationController?.sourceView = button
        sheet.popoverPresentationController?.sourceRect = button.bounds
        present(sheet,animated:true)
    }
}

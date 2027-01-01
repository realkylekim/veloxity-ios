import QuickLookThumbnailing
import UIKit

/// A file on its way in, on its way out, or only being read before it leaves.
@MainActor @Observable final class MeshReading { let name:String, bytes:Int64; var part = 0.0; init(_ name:String,_ bytes:Int64) { self.name = name; self.bytes = bytes } }

/// What a file in a conversation is doing right now, in one place for the bubble, its commands and the ear.
@MainActor struct MeshFileState:Equatable {
    var icon:String, detail:String, part:Double? = nil, moving = false, trouble = false
    static func of(_ hub:MeshHub,_ chat:MeshChat,_ entry:MeshEntry) -> MeshFileState {
        guard let piece = entry.note.piece else { return .init(icon:"doc",detail:"") }
        let size = MeshNames.size(piece.bytes), kind = kind(piece.name)
        guard let parcel = piece.parcel else { return .init(icon:kind,detail:size) }
        if entry.author == nil {
            let others = hub.others(chat), done = entry.fetched?.count ?? 0, going = (hub.giving[parcel.id] ?? [:]).filter { $0.value < piece.bytes && entry.fetched?.contains($0.key) != true }
            if let most = going.values.max(), most > 0 { return .init(icon:"arrow.up",detail:meshText("%1$@ of %2$@ fetched",MeshNames.size(most),size),part:Double(most) / Double(piece.bytes),moving:true) }
            if others.count > 1, done > 0 { return .init(icon:kind,detail:size + ", " + meshText("%1$lld of %2$lld have it",done,others.count)) }
            return .init(icon:kind,detail:done > 0 ? meshText("%1$@, %2$@ has it",size,hub.title(chat)) : meshText("%@, waiting to be fetched",size))
        }
        if entry.file != nil { return .init(icon:kind,detail:size) }
        guard let live = hub.getting.first(where:{ $0.id == parcel.id && $0.state != .done }) else { return .init(icon:"arrow.down",detail:meshText("%@, tap to get it",size)) }
        let part = Double(live.done) / Double(max(1,piece.bytes))
        switch live.state {
        case .running,.waiting:
            guard !live.from.isEmpty else { return .init(icon:"pause.fill",detail:meshText("Waiting for a device that has it"),part:part) }
            let left = live.rate > 0 ? Double(piece.bytes - live.done) / live.rate : 0
            let far = MeshNames.size(live.done) + " / " + size
            return .init(icon:"pause.fill",detail:left >= 1 ? meshText("%1$@, %2$@ left",far,Duration.seconds(left).formatted(.units(allowed:[.hours,.minutes,.seconds],width:.narrow,maximumUnitCount:1))) : far,part:part,moving:true)
        case .checking: return .init(icon:"checkmark",detail:meshText("Checking every byte"),part:1,moving:true)
        case .paused: return .init(icon:"play.fill",detail:MeshState.text(live),part:part)
        default: return .init(icon:"arrow.clockwise",detail:MeshState.text(live),part:part,trouble:true)
        }
    }
    static func kind(_ name:String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": "doc.richtext"; case "zip","rar","7z","gz","tar": "doc.zipper"; case "mov","mp4","m4v","avi","mkv": "film"; case "mp3","m4a","wav","aac","flac","aiff": "music.note"
        case "jpg","jpeg","png","heic","gif","webp","tiff": "photo"; case "csv","xls","xlsx","numbers": "tablecells"; case "txt","md","rtf","doc","docx","pages": "doc.text"; default: "doc"
        }
    }
}

/// The bubble of a file. The ring around its picture is as full as the file is here, or there.
final class MeshFileBubble:UIControl {
    private let chat:String, entry:String, reading:MeshReading?
    private let hub = StarMesh.shared.hub
    private let bed = MessageSurface(), disc = UIView(), picture = UIImageView(), glyph = UIImageView(), name = UILabel(), detail = UILabel()
    private let track = CAShapeLayer(), ring = CAShapeLayer()
    private var shown:MeshFileState?, drawn:String?
    private static let pictures = NSCache<NSString,UIImage>()

    init(chat:String = "",entry:String = "",reading:MeshReading? = nil,outgoing:Bool,tap:@escaping ()->Void) {
        self.chat = chat; self.entry = entry; self.reading = reading
        super.init(frame:.zero)
        let ink = outgoing ? TideTheme.bubbleInk : TideTheme.ink.color
        bed.outgoing = outgoing; bed.isUserInteractionEnabled = false
        install(bed); bed.pinEdges(to:self)
        disc.backgroundColor = ink.withAlphaComponent(0.10); disc.layer.cornerRadius = 23; disc.isUserInteractionEnabled = false
        picture.contentMode = .scaleAspectFill; picture.clipsToBounds = true; picture.layer.cornerRadius = 20
        glyph.contentMode = .center; glyph.tintColor = ink
        for line in [track,ring] { line.fillColor = nil; line.lineWidth = 2.6; line.lineCap = .round; disc.layer.addSublayer(line); line.isHidden = true }
        ring.strokeEnd = 0
        name.font = UIFontMetrics(forTextStyle:.subheadline).scaledFont(for:.face(ofSize:15.5,weight:.medium)); name.textColor = ink; name.numberOfLines = 2; name.lineBreakMode = .byTruncatingMiddle
        detail.font = UIFontMetrics(forTextStyle:.footnote).scaledFont(for:.digits(ofSize:13,weight:.regular)); detail.textColor = ink.withAlphaComponent(0.7); detail.numberOfLines = 2
        for one in [name,detail] { one.adjustsFontForContentSizeCategory = true }
        let words = UIStackView(arrangedSubviews:[name,detail]); words.axis = .vertical; words.spacing = 2
        let row = UIStackView(arrangedSubviews:[disc,words]); row.alignment = .center; row.spacing = 12; row.isUserInteractionEnabled = false
        install(row); disc.install(picture); disc.install(glyph)
        let wide = widthAnchor.constraint(equalToConstant:276); wide.priority = .defaultHigh
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo:leadingAnchor,constant:11),row.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-16),
            row.topAnchor.constraint(equalTo:topAnchor,constant:10),row.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-10),
            disc.widthAnchor.constraint(equalToConstant:46),disc.heightAnchor.constraint(equalToConstant:46),
            picture.centerXAnchor.constraint(equalTo:disc.centerXAnchor),picture.centerYAnchor.constraint(equalTo:disc.centerYAnchor),picture.widthAnchor.constraint(equalToConstant:40),picture.heightAnchor.constraint(equalToConstant:40),
            glyph.centerXAnchor.constraint(equalTo:disc.centerXAnchor),glyph.centerYAnchor.constraint(equalTo:disc.centerYAnchor),wide
        ])
        addAction(UIAction { _ in TouchFeedback.shared.play(.confirm); tap() },for:.touchUpInside)
        isAccessibilityElement = true; accessibilityTraits = .button; isEnabled = reading == nil
        refresh()
    }
    required init?(coder:NSCoder) { fatalError() }
    override var isHighlighted:Bool { didSet { UIView.animate(withDuration:0.16) { self.alpha = self.isHighlighted ? 0.72 : 1 } } }
    override func layoutSubviews() {
        super.layoutSubviews()
        let path = UIBezierPath(arcCenter:.init(x:23,y:23),radius:21.7,startAngle:-.pi / 2,endAngle:.pi * 1.5,clockwise:true).cgPath
        track.path = path; ring.path = path; track.frame = disc.bounds; ring.frame = disc.bounds
        track.strokeColor = name.textColor.resolvedColor(with:traitCollection).withAlphaComponent(0.16).cgColor; ring.strokeColor = (bed.outgoing ? name.textColor : TideTheme.controlAccent.color).resolvedColor(with:traitCollection).cgColor
    }
    /// Follows the transfer by itself, so the conversation around it stays still.
    override func updateProperties() { super.updateProperties(); refresh() }
    private func refresh() {
        let next:MeshFileState, title:String, file:URL?
        if let reading { next = .init(icon:MeshFileState.kind(reading.name),detail:meshText("Getting %@ ready",MeshNames.size(reading.bytes)),part:reading.part,moving:true); title = reading.name; file = nil }
        else {
            guard let talk = hub.chats[chat], let one = talk.entries.first(where:{ $0.id == entry }) else { return }
            next = .of(hub,talk,one); title = one.note.piece?.name ?? ""; file = one.file.map { hub.archive.files.appending(path:$0) }
        }
        if name.text != title { name.text = title }
        if let file, drawn != file.lastPathComponent { drawn = file.lastPathComponent; draw(file) }
        guard next != shown else { return }
        let old = shown; shown = next
        detail.text = next.detail; detail.textColor = next.trouble ? .systemRed : name.textColor.withAlphaComponent(0.7)
        if old?.icon != next.icon || old == nil { glyph.image = UIImage(icon:next.icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.medium)) }
        shade()
        track.isHidden = next.part == nil; ring.isHidden = next.part == nil
        CATransaction.begin(); CATransaction.setAnimationDuration(old?.part == nil || UIAccessibility.isReduceMotionEnabled ? 0 : 0.9); CATransaction.setAnimationTimingFunction(.init(name:.linear)); ring.strokeEnd = max(0.02,next.part ?? 0); CATransaction.commit()
        accessibilityLabel = title; accessibilityValue = next.detail
    }
    private func shade() { glyph.isHidden = picture.image != nil && shown?.part == nil; picture.alpha = shown?.part == nil ? 1 : 0.35 }
    /// A look at the first page or picture of the file.
    private func draw(_ url:URL) {
        let key = url.lastPathComponent as NSString
        if let known = Self.pictures.object(forKey:key) { picture.image = known; shade(); return }
        let ask = QLThumbnailGenerator.Request(fileAt:url,size:.init(width:40,height:40),scale:max(2,traitCollection.displayScale),representationTypes:.thumbnail)
        Task { [weak self] in
            guard let made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for:ask) else { return }
            Self.pictures.setObject(made.uiImage,forKey:key)
            guard let self else { return }
            UIView.transition(with:picture,duration:0.25,options:.transitionCrossDissolve) { self.picture.image = made.uiImage; self.shade() }
        }
    }
}

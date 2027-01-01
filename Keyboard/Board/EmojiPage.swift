import Accelerate
import UIKit

/// Emoji by group, with the ones someone uses first. The list fills the whole keyboard and grows soft where it leaves it.
final class EmojiPage:UIView,UICollectionViewDataSource,UICollectionViewDelegateFlowLayout {
    var onPick:((String)->Void)?, onSearch:(()->Void)?, onLetters:(()->Void)?, onDelete:((Int)->Void)?, onGif:((String)->Void)?, onCopy:((Data)->Void)?, onSeek:(()->Void)?
    private let list:UICollectionView, veil = CAGradientLayer(), sheet = UIView()
    private let groups = GroupStrip()
    let gifs = GifPage()
    private let sources = GifSources()
    private static let names = ["Recent","Smileys","People","Nature","Food","Activities","Travel","Objects","Flags","Symbols"]
    private var sections:[[String]] = []
    private var timer:Timer?
    private let home = UIButton(type:.system), find:UIButton, gif = UIButton(type:.system), back:UIButton
    private static let foot:CGFloat = 42, soft:CGFloat = 34

    override init(frame:CGRect) {
        let flow = UICollectionViewFlowLayout()
        flow.minimumLineSpacing = 0
        flow.minimumInteritemSpacing = 0
        list = UICollectionView(frame:.zero,collectionViewLayout:flow)
        weak var me:EmojiPage?
        find = .pictured(.search,"Search emoji",id:"emoji.search",size:21) { guard let me else { return }; me.groups.dimmed ? me.onSeek?() : me.onSearch?() }
        back = .pictured(.delete,"Delete",id:"emoji.delete") {}
        super.init(frame:frame)
        me = self
        list.backgroundColor = .clear
        list.showsVerticalScrollIndicator = false
        list.dataSource = self
        list.delegate = self
        list.register(EmojiCell.self,forCellWithReuseIdentifier:"cell")
        list.register(EmojiHead.self,forSupplementaryViewOfKind:UICollectionView.elementKindSectionHeader,withReuseIdentifier:"head")
        list.contentInset = UIEdgeInsets(top:6,left:0,bottom:Self.foot + 6,right:0)
        // The system's own edge tints what it blurs. Here the emoji themselves grow soft and leave nothing behind.
        if #available(iOS 26,*) { for edge in [list.topEdgeEffect,list.bottomEdgeEffect,list.leftEdgeEffect,list.rightEdgeEffect] { edge.isHidden = true } }
        veil.colors = [0,0.10,0.42,0.80,1,1,0.72,0.22,0,0].map { UIColor(white:0,alpha:$0).cgColor }
        sheet.layer.mask = veil
        sheet.addSubview(list)
        groups.onPick = { [weak self] index in self?.jump(index) }
        home.titleLabel?.font = .systemFont(ofSize:16)
        home.setTitle("ABC",for:.normal)
        home.accessibilityIdentifier = "emoji.letters"
        home.accessibilityLabel = KeyWords.say("Letters")
        gif.titleLabel?.font = .systemFont(ofSize:14.5,weight:.semibold)
        gif.setTitle("GIF",for:.normal)
        gif.accessibilityIdentifier = "emoji.gif"
        gif.addAction(UIAction { [weak self] _ in self?.show(gifs:self?.gifs.isHidden == true) },for:.touchUpInside)
        home.addAction(UIAction { [weak self] _ in self?.onLetters?() },for:.touchUpInside)
        back.addAction(UIAction { [weak self] _ in
            var step = 0
            self?.onDelete?(0)
            self?.timer = Timer.scheduledTimer(withTimeInterval:0.12,repeats:true) { _ in MainActor.assumeIsolated { step += 1; if step > 3 { self?.onDelete?(step) } } }
        },for:.touchDown)
        for event in [UIControl.Event.touchUpInside,.touchUpOutside,.touchCancel] { back.addAction(UIAction { [weak self] _ in self?.timer?.invalidate() },for:event) }
        for view in [home,gif] { view.setTitleColor(KeyInk.text,for:.normal) }
        for view in [find,back,gif] { view.tintColor = KeyInk.text }
        gifs.isHidden = true
        gifs.onPick = { [weak self] name in self?.onGif?(name) }
        gifs.onCopy = { [weak self] data in self?.onCopy?(data) }
        gifs.onShelf = { [weak self] in self?.showSources() }
        sources.onPick = { [weak self] shelf in self?.gifs.choose(shelf) }
        sources.onClear = { [weak self] in self?.gifs.find("") }
        sources.isHidden = true
        for view in [sheet,gifs,groups,sources,home,find,gif,back] { addSubview(view) }
    }
    required init?(coder:NSCoder) { fatalError() }
    func fill(_ used:[String:Int],access:Bool,library:GifPage.Library,language:String) {
        let recent = used.sorted { ($0.value,$0.key) > ($1.value,$1.key) }.prefix(27).map(\.key)
        let all = Dictionary(grouping:EmojiIndex.shared.items,by:\.group)
        sections = [recent] + (0..<9).map { all[$0]?.map(\.text) ?? [] }
        list.reloadData()
        list.contentOffset.y = -list.contentInset.top
        groups.select(recent.isEmpty ? 1 : 0)
        gifs.fill(access:access,library:library,language:language)
        show(gifs:false,animated:false)
    }
    /// Opens on the pictures that were searched for.
    func find(_ words:String) { show(gifs:true,animated:false); gifs.find(words); showSources() }
    private func showSources() {
        sources.show(gifs.shelf,words:gifs.feed.words,credited:gifs.shelf == .library && gifs.library == .ready)
        let seeks = !groups.dimmed || gifs.library == .ready
        find.isEnabled = seeks
        find.alpha = seeks ? 1 : 0.35
    }
    private func show(gifs on:Bool,animated:Bool = true) {
        gifs.play(on)
        // The same place leads there and back.
        gif.setTitle(on ? nil : "GIF",for:.normal)
        gif.setImage(on ? KeyGlyph.face.image(22) : nil,for:.normal)
        gif.accessibilityLabel = on ? KeyWords.say("Emoji") : "GIF"
        find.accessibilityLabel = KeyWords.say(on ? "Search GIPHY" : "Search emoji")
        groups.dimmed = on
        groups.isHidden = on; back.isHidden = on
        sources.isHidden = !on
        showSources()
        guard animated, gifs.isHidden == on else { gifs.isHidden = !on; gifs.alpha = 1; sheet.isHidden = on; sheet.alpha = 1; return }
        gifs.isHidden = false; sheet.isHidden = false
        let come = on ? gifs : sheet, go = on ? sheet : gifs
        come.alpha = 0
        if !KeyMotion.still { come.transform = CGAffineTransform(translationX:on ? 24 : -24,y:0) }
        KeyMotion.spring(0.34,0.12) { come.transform = .identity }
        KeyMotion.fade(0.18) { come.alpha = 1; go.alpha = 0 } done:{ [weak self] _ in guard let self else { return }; let now = groups.dimmed; gifs.isHidden = !now; sheet.isHidden = now }
    }
    private func jump(_ index:Int) {
        if groups.dimmed { show(gifs:false) }
        guard sections.indices.contains(index), !sections[index].isEmpty, let head = list.collectionViewLayout.layoutAttributesForSupplementaryView(ofKind:UICollectionView.elementKindSectionHeader,at:IndexPath(item:0,section:index)) else { return }
        let end = list.contentSize.height + list.contentInset.bottom - list.bounds.height
        list.setContentOffset(CGPoint(x:0,y:min(max(-list.contentInset.top,end),head.frame.minY - 4)),animated:false)
        groups.select(index)
        soften()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let foot = Self.foot, y = bounds.height - foot
        sheet.frame = bounds
        gifs.frame = bounds
        gifs.foot = foot
        if list.frame != bounds { list.frame = bounds; list.collectionViewLayout.invalidateLayout() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        veil.frame = bounds
        let h = max(1,bounds.height), top = Self.soft
        veil.locations = [0,top * 0.25,top * 0.5,top * 0.75,top,y - 16,y - 9,y - 2,y + 5,h].map { NSNumber(value:Double($0 / h)) }
        CATransaction.commit()
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        func place(_ view:UIView,_ rect:CGRect) { view.frame = rtl ? CGRect(x:bounds.width - rect.maxX,y:rect.minY,width:rect.width,height:rect.height) : rect }
        place(home,CGRect(x:4,y:y,width:46,height:foot))
        place(find,CGRect(x:50,y:y,width:38,height:foot))
        place(gif,CGRect(x:90,y:y + 6,width:42,height:foot - 12))
        place(back,CGRect(x:bounds.width - 48,y:y,width:44,height:foot))
        place(groups,CGRect(x:136,y:y,width:max(0,bounds.width - 136 - 50),height:foot))
        place(sources,CGRect(x:134,y:y,width:max(0,bounds.width - 134 - 14),height:foot))
        soften()
    }
    /// Emoji that near an edge turn into a blurred copy of themselves, step by step.
    private func soften() {
        let top = list.contentOffset.y, end = top + bounds.height - Self.foot
        for case let cell as EmojiCell in list.visibleCells {
            let y = cell.frame.midY
            cell.softness = max(1 - (y - top - 4) / Self.soft,1 - (end - y - 2) / 22)
        }
    }
    func numberOfSections(in view:UICollectionView) -> Int { sections.count }
    func collectionView(_ view:UICollectionView,numberOfItemsInSection section:Int) -> Int { sections[section].count }
    func collectionView(_ view:UICollectionView,cellForItemAt path:IndexPath) -> UICollectionViewCell {
        let cell = view.dequeueReusableCell(withReuseIdentifier:"cell",for:path) as! EmojiCell
        cell.show(sections[path.section][path.item])
        return cell
    }
    func collectionView(_ view:UICollectionView,viewForSupplementaryElementOfKind kind:String,at path:IndexPath) -> UICollectionReusableView {
        let head = view.dequeueReusableSupplementaryView(ofKind:kind,withReuseIdentifier:"head",for:path) as! EmojiHead
        head.label.text = KeyWords.say(Self.names[path.section])
        return head
    }
    func collectionView(_ view:UICollectionView,layout:UICollectionViewLayout,referenceSizeForHeaderInSection section:Int) -> CGSize { sections[section].isEmpty ? .zero : CGSize(width:view.bounds.width,height:26) }
    func collectionView(_ view:UICollectionView,layout:UICollectionViewLayout,sizeForItemAt path:IndexPath) -> CGSize {
        let room = view.bounds.width - 12, columns = max(7,floor(room / 43))
        return CGSize(width:floor(room / columns * 100) / 100 - 0.01,height:44)
    }
    func collectionView(_ view:UICollectionView,layout:UICollectionViewLayout,insetForSectionAt section:Int) -> UIEdgeInsets { sections[section].isEmpty ? .zero : UIEdgeInsets(top:0,left:6,bottom:4,right:6) }
    func collectionView(_ view:UICollectionView,didSelectItemAt path:IndexPath) { onPick?(sections[path.section][path.item]) }
    func collectionView(_ view:UICollectionView,willDisplay cell:UICollectionViewCell,forItemAt path:IndexPath) { (cell as? EmojiCell)?.softness = 0 }
    func scrollViewDidScroll(_ view:UIScrollView) {
        soften()
        guard view.isDragging || view.isDecelerating, let path = list.indexPathForItem(at:CGPoint(x:28,y:view.contentOffset.y + 48)) else { return }
        groups.select(path.section)
    }
}

private final class EmojiHead:UICollectionReusableView {
    let label = UILabel()
    override init(frame:CGRect) {
        super.init(frame:frame)
        label.font = .systemFont(ofSize:13,weight:.medium)
        label.textColor = KeyInk.quiet
        label.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        label.frame = bounds.insetBy(dx:13,dy:0)
        addSubview(label)
    }
    required init?(coder:NSCoder) { fatalError() }
}

private final class EmojiCell:UICollectionViewCell {
    private let label = UILabel(), mist = UIImageView()
    private static let mists:NSCache<NSString,UIImage> = { let store = NSCache<NSString,UIImage>(); store.countLimit = 90; return store }()
    private var text = ""
    override init(frame:CGRect) {
        super.init(frame:frame)
        label.textAlignment = .center
        label.font = .systemFont(ofSize:31)
        label.frame = contentView.bounds
        label.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        mist.contentMode = .center
        mist.frame = contentView.bounds
        mist.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        mist.alpha = 0
        contentView.addSubview(label)
        contentView.addSubview(mist)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder:NSCoder) { fatalError() }
    func show(_ text:String) {
        self.text = text
        label.attributedText = nil
        label.text = text
        TaiwanFlag.mend(label)
        accessibilityLabel = text
        mist.image = nil
        softness = 0
    }
    /// 0 is sharp, 1 is gone soft.
    var softness:CGFloat = 0 {
        didSet {
            let part = min(1,max(0,softness))
            guard part > 0 else { if oldValue > 0 || label.alpha < 1 { label.alpha = 1; mist.alpha = 0 }; return }
            if mist.image == nil { mist.image = blurred() }
            label.alpha = max(0,1 - part * 1.5)
            mist.alpha = min(1,part * 1.8)
        }
    }
    private func blurred() -> UIImage? {
        if let known = Self.mists.object(forKey:text as NSString) { return known }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.5
        format.preferredRange = .standard
        let sharp = UIGraphicsImageRenderer(size:CGSize(width:58,height:58),format:format).image { _ in
            let size = label.intrinsicContentSize
            (label.attributedText ?? NSAttributedString()).draw(at:CGPoint(x:(58 - size.width) / 2,y:(58 - size.height) / 2))
        }
        guard let image = sharp.cgImage, let soft = Self.blur(image) else { return nil }
        let out = UIImage(cgImage:soft,scale:1.5,orientation:.up)
        Self.mists.setObject(out,forKey:text as NSString)
        return out
    }
    private static func blur(_ image:CGImage) -> CGImage? {
        guard var format = vImage_CGImageFormat(bitsPerComponent:8,bitsPerPixel:32,colorSpace:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedFirst.rawValue)) else { return nil }
        var from = vImage_Buffer(), to = vImage_Buffer()
        guard vImageBuffer_InitWithCGImage(&from,&format,nil,image,vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return nil }
        defer { free(from.data) }
        guard vImageBuffer_Init(&to,from.height,from.width,32,vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return nil }
        defer { free(to.data) }
        vImageTentConvolve_ARGB8888(&from,&to,nil,0,0,13,13,nil,vImage_Flags(kvImageEdgeExtend))
        return vImageCreateCGImageFromBuffer(&to,&format,nil,nil,vImage_Flags(kvImageNoFlags),nil)?.takeRetainedValue()
    }
    override var isHighlighted:Bool { didSet { KeyMotion.spring(isHighlighted ? 0.1 : 0.4,isHighlighted ? 0 : 0.42) { self.label.transform = self.isHighlighted ? CGAffineTransform(scaleX:1.28,y:1.28) : .identity } } }
}

/// The groups as small pictures. A finger runs along them, and the disc follows it.
private final class GroupStrip:UIView {
    var onPick:((Int)->Void)?
    var dimmed = false { didSet { paint() } }
    private let disc = UIView()
    private let icons:[UIImageView]
    private var at = 1
    private let tick = UISelectionFeedbackGenerator()
    init() {
        icons = [KeyGlyph.clock,.face,.people,.nature,.food,.play,.travel,.things,.flags,.signs].map { UIImageView(image:$0.image(18,weight:1.6)) }
        super.init(frame:.zero)
        disc.backgroundColor = KeyInk.letter
        disc.isUserInteractionEnabled = false
        addSubview(disc)
        for icon in icons { icon.contentMode = .center; addSubview(icon) }
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityIdentifier = "emoji.group"
        accessibilityLabel = KeyWords.say("Emoji")
        paint()
    }
    required init?(coder:NSCoder) { fatalError() }
    private var step:CGFloat { bounds.width / CGFloat(icons.count) }
    private var rtl:Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }
    private func center(_ index:Int) -> CGPoint { CGPoint(x:(CGFloat(rtl ? icons.count - 1 - index : index) + 0.5) * step,y:bounds.midY) }
    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(30,max(22,step + 2))
        disc.bounds.size = CGSize(width:side,height:side)
        disc.layer.cornerRadius = side / 2
        disc.center = center(at)
        for (index,icon) in icons.enumerated() { icon.bounds.size = CGSize(width:20,height:20); icon.center = center(index) }
    }
    func select(_ index:Int) {
        guard index != at else { return }
        let far = abs(index - at)
        at = index
        KeyMotion.spring(0.32,far > 2 ? 0.08 : 0.22) { self.disc.center = self.center(index) }
        paint()
    }
    private func paint() {
        disc.alpha = dimmed ? 0 : 1
        for (index,icon) in icons.enumerated() { icon.tintColor = index == at && !dimmed ? KeyInk.text : KeyInk.quiet }
    }
    private func touch(_ touches:Set<UITouch>) {
        guard let x = touches.first?.location(in:self).x, step > 0 else { return }
        let raw = min(icons.count - 1,max(0,Int(x / step))), index = rtl ? icons.count - 1 - raw : raw
        guard index != at || dimmed else { return }
        tick.selectionChanged()
        onPick?(index)
    }
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent?) { touch(touches) }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent?) { touch(touches) }
    override func accessibilityIncrement() { onPick?(min(icons.count - 1,at + 1)) }
    override func accessibilityDecrement() { onPick?(max(0,at - 1)) }
}

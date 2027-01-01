import ImageIO
import UIKit

/// Moving pictures from GIPHY, or someone's own. Never both in one list. iOS lets a keyboard type text only, so a tap
/// copies the picture and says what comes next.
final class GifPage:UIView,UICollectionViewDataSource,UICollectionViewDelegate {
    enum Shelf { case library, own }
    /// Why the library cannot be searched right now.
    enum Library { case ready, off, keyless, closed }
    var onPick:((String)->Void)?, onCopy:((Data)->Void)?, onShelf:(()->Void)?
    var foot:CGFloat = 42 { didSet { if foot != oldValue { list.contentInset.bottom = foot + 6 } } }
    private(set) var shelf = Shelf.library, library = Library.off
    let feed = GiphyFeed()
    private let flow = GifFlow()
    private lazy var list = UICollectionView(frame:.zero,collectionViewLayout:flow)
    private let note = UILabel(), again:UIButton, wait = UIActivityIndicatorView(style:.medium), veil = CAGradientLayer(), sheet = UIView()
    private var names:[String] = []
    private var access = false, language = "", runs = false
    private var copying:Task<Void,Never>?

    override init(frame:CGRect) {
        weak var me:GifPage?
        again = .worded("Try again",id:"gif.again") { me?.feed.again() }
        super.init(frame:frame)
        me = self
        flow.shape = { [weak self] index in
            guard let self, shelf == .library, feed.pictures.indices.contains(index) else { return CGSize(width:5,height:4) }
            return feed.pictures[index].shape
        }
        list.backgroundColor = .clear
        list.showsVerticalScrollIndicator = false
        list.dataSource = self
        list.delegate = self
        list.contentInset = UIEdgeInsets(top:12,left:0,bottom:48,right:0)
        list.register(GifCell.self,forCellWithReuseIdentifier:"gif")
        if #available(iOS 26,*) { for edge in [list.topEdgeEffect,list.bottomEdgeEffect] { edge.isHidden = true } }
        note.font = .systemFont(ofSize:15.5)
        note.textColor = KeyInk.quiet
        note.textAlignment = .center
        note.numberOfLines = 0
        note.accessibilityIdentifier = "gif.note"
        again.setTitleColor(KeyInk.text,for:.normal)
        wait.hidesWhenStopped = true
        wait.color = KeyInk.quiet
        veil.colors = [0,0.45,1,1,0.4,0,0].map { UIColor(white:0,alpha:$0).cgColor }
        sheet.layer.mask = veil
        sheet.addSubview(list)
        for view in [sheet,note,again,wait] { addSubview(view) }
        feed.onChange = { [weak self] had in self?.fed(had) }
    }
    required init?(coder:NSCoder) { fatalError() }

    func fill(access:Bool,library:Library,language:String) {
        self.access = access
        self.library = library
        self.language = language
        names = GifShelf.all
        if library != .ready, !names.isEmpty { shelf = .own }
        list.reloadData()
        tell()
    }
    func choose(_ next:Shelf) {
        guard next != shelf else { return }
        shelf = next
        if runs, next == .library, library == .ready { feed.show(feed.words,language:language) }
        renew()
    }
    /// Empty words bring back what is popular.
    func find(_ words:String) {
        guard library == .ready else { return }
        shelf = .library
        feed.show(words,language:language)
        renew()
    }
    private func renew() {
        list.reloadData()
        list.setContentOffset(CGPoint(x:0,y:-list.contentInset.top),animated:false)
        tell()
        onShelf?()
        guard window != nil, !KeyMotion.still else { return }
        list.alpha = 0
        KeyMotion.fade(0.2) { self.list.alpha = 1 }
    }
    private func fed(_ had:Int) {
        guard shelf == .library else { return }
        let now = feed.pictures.count
        if had > 0, now > had, list.numberOfItems(inSection:0) == had { UIView.performWithoutAnimation { list.insertItems(at:(had..<now).map { IndexPath(item:$0,section:0) }) } }
        else if list.numberOfItems(inSection:0) != now { list.reloadData() }
        tell()
    }
    /// One sentence when there is nothing to show, and what helps.
    private func tell() {
        var words:String?, retry = false, busy = false
        if shelf == .own { words = names.isEmpty ? KeyWords.say("Add GIFs from your photos in Veloxity, under Settings, Keyboard.") : access ? nil : KeyWords.say("Copying a GIF needs Full Access.") }
        else {
            switch library {
            case .off: words = KeyWords.say("To search GIPHY from here, turn it on in Veloxity, under Settings, Keyboard, GIFs.")
            case .keyless: words = KeyWords.say("GIPHY needs a key first. Add it in Veloxity, under Settings, Keyboard, GIFs.")
            case .closed: words = KeyWords.say("Searching for GIFs needs Full Access.")
            case .ready:
                switch feed.state {
                case .idle, .loading: busy = feed.pictures.isEmpty
                case .ready: if feed.pictures.isEmpty { words = KeyWords.say("No GIFs for “%@”.",feed.words) }
                case .failed(.offline): words = KeyWords.say("GIPHY can’t be reached. Check the connection."); retry = true
                case .failed(.busy): words = KeyWords.say("GIPHY allows no more searches for now. Try again in a while."); retry = true
                case .failed(.key): words = KeyWords.say("GIPHY did not accept the key. Check it in Veloxity, under Settings, Keyboard, GIFs.")
                case .failed(.other): words = KeyWords.say("GIPHY did not answer."); retry = true
                }
            }
        }
        note.text = words
        note.isHidden = words == nil
        again.isHidden = !retry
        busy ? wait.startAnimating() : wait.stopAnimating()
        sheet.alpha = shelf == .own && !access ? 0.35 : 1
        setNeedsLayout()
    }
    func play(_ on:Bool) {
        runs = on
        if on {
            if shelf == .library, library == .ready { feed.show(feed.words,language:language) }
            list.reloadData()
        } else {
            for case let cell as GifCell in list.visibleCells { cell.stop() }
            feed.stop()
            copying?.cancel()
        }
        tell()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        sheet.frame = bounds
        if list.frame != bounds { list.frame = bounds; flow.invalidateLayout() }
        let room = max(0,bounds.height - foot), size = note.sizeThatFits(CGSize(width:max(0,bounds.width - 72),height:room)), retry = again.isHidden ? 0 : 44.0
        note.frame = CGRect(x:36,y:(room - size.height - retry) / 2,width:max(0,bounds.width - 72),height:size.height)
        again.frame = CGRect(x:bounds.midX - 80,y:note.frame.maxY + 2,width:160,height:42)
        wait.center = CGPoint(x:bounds.midX,y:room / 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        veil.frame = bounds
        let h = max(1,bounds.height), y = h - foot
        veil.locations = [0,9,22,y - 14,y - 4,y + 4,h].map { NSNumber(value:Double($0 / h)) }
        CATransaction.commit()
    }
    func collectionView(_ view:UICollectionView,numberOfItemsInSection section:Int) -> Int { shelf == .own ? names.count : library == .ready ? feed.pictures.count : 0 }
    func collectionView(_ view:UICollectionView,cellForItemAt path:IndexPath) -> UICollectionViewCell {
        let cell = view.dequeueReusableCell(withReuseIdentifier:"gif",for:path) as! GifCell
        if shelf == .own { cell.show(GifShelf.url(names[path.item]),plays:runs) } else { cell.show(feed.pictures[path.item],plays:runs) }
        return cell
    }
    func collectionView(_ view:UICollectionView,didEndDisplaying cell:UICollectionViewCell,forItemAt path:IndexPath) { (cell as? GifCell)?.stop() }
    func scrollViewDidScroll(_ view:UIScrollView) { if shelf == .library, view.contentOffset.y > 0, view.contentOffset.y + view.bounds.height * 2 > view.contentSize.height { feed.more() } }
    func collectionView(_ view:UICollectionView,didSelectItemAt path:IndexPath) {
        guard access, let cell = view.cellForItem(at:path) as? GifCell else { return }
        copying?.cancel()
        for case let other as GifCell in view.visibleCells where other !== cell { other.tell(nil) }
        guard shelf == .library else {
            guard names.indices.contains(path.item) else { return }
            onPick?(names[path.item])
            cell.tell(KeyWords.say("Copied. Now paste it"),leaves:true)
            return
        }
        guard feed.pictures.indices.contains(path.item) else { return }
        let picture = feed.pictures[path.item]
        cell.tell(KeyWords.say("Copying…"))
        copying = Task { [weak self,weak cell] in
            let data = try? await Giphy.load(URLRequest(url:picture.full))
            guard let self, !Task.isCancelled else { return }
            if let data { onCopy?(data) }
            if cell?.id == picture.id { cell?.tell(KeyWords.say(data == nil ? "GIPHY did not answer." : "Copied. Now paste it"),leaves:true) }
        }
    }
}

/// Columns of one width. Each picture keeps its shape and goes where there is most room.
private final class GifFlow:UICollectionViewLayout {
    var shape:((Int)->CGSize)?
    private var places:[UICollectionViewLayoutAttributes] = [], high:CGFloat = 0, wide:CGFloat = 0
    override func prepare() {
        super.prepare()
        guard let view = collectionView, view.bounds.width > 40 else { return }
        wide = view.bounds.width
        let gap:CGFloat = 5, side:CGFloat = 8, room = wide - side * 2, columns = max(3,Int(room / 132)), width = (room - CGFloat(columns - 1) * gap) / CGFloat(columns)
        var ends = Array(repeating:CGFloat(0),count:columns)
        places = (0..<view.numberOfItems(inSection:0)).map { index in
            let size = shape?(index) ?? CGSize(width:1,height:1), column = ends.indices.min { ends[$0] < ends[$1] }!
            // Very tall ones are cropped, so that one picture never fills the page.
            let height = (width * min(1.35,max(0.5,size.height / size.width))).rounded()
            let place = UICollectionViewLayoutAttributes(forCellWith:IndexPath(item:index,section:0))
            place.frame = CGRect(x:side + CGFloat(column) * (width + gap),y:ends[column],width:width,height:height)
            ends[column] += height + gap
            return place
        }
        high = max(0,(ends.max() ?? 0) - gap)
    }
    override var collectionViewContentSize:CGSize { CGSize(width:wide,height:high) }
    override var flipsHorizontallyInOppositeLayoutDirection:Bool { true }
    override func shouldInvalidateLayout(forBoundsChange next:CGRect) -> Bool { next.width != wide }
    override func layoutAttributesForElements(in rect:CGRect) -> [UICollectionViewLayoutAttributes]? { places.filter { $0.frame.intersects(rect) } }
    override func layoutAttributesForItem(at path:IndexPath) -> UICollectionViewLayoutAttributes? { places.indices.contains(path.item) ? places[path.item] : nil }
}

private final class GifCell:UICollectionViewCell {
    private let picture = UIImageView(), word = UILabel()
    private var run = 0, runs = false, load:Task<Void,Never>?
    private(set) var id = ""
    override init(frame:CGRect) {
        super.init(frame:frame)
        contentView.layer.cornerRadius = 10
        contentView.layer.cornerCurve = .continuous
        contentView.clipsToBounds = true
        contentView.backgroundColor = KeyInk.action
        picture.contentMode = .scaleAspectFill
        picture.frame = contentView.bounds
        picture.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        word.frame = contentView.bounds
        word.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        word.font = .systemFont(ofSize:14.5,weight:.semibold)
        word.textColor = .white
        word.textAlignment = .center
        word.numberOfLines = 3
        word.backgroundColor = UIColor(white:0,alpha:0.58)
        word.alpha = 0
        contentView.addSubview(picture)
        contentView.addSubview(word)
        isAccessibilityElement = true
        accessibilityTraits = [.image,.button]
        accessibilityIdentifier = "gif.item"
    }
    required init?(coder:NSCoder) { fatalError() }
    private func clean(_ id:String,_ title:String) {
        stop()
        self.id = id
        word.alpha = 0
        picture.image = nil
        accessibilityLabel = title
    }
    func show(_ url:URL?,plays:Bool) {
        clean(url?.lastPathComponent ?? "","GIF")
        guard plays, let url else { return }
        play { CGAnimateImageAtURLWithBlock(url as CFURL,nil,$0) }
    }
    func show(_ found:Giphy.Picture,plays:Bool) {
        clean(found.id,found.title)
        guard plays else { return }
        load = Task { [weak self] in
            for url in found.preview == found.plain ? [found.plain] : [found.preview,found.plain] {
                guard let data = try? await Giphy.load(URLRequest(url:url)) else { if Task.isCancelled { return }; continue }
                guard let self, !Task.isCancelled else { return }
                if play({ CGAnimateImageDataWithBlock(data as CFData,nil,$0) }) { return }
            }
        }
    }
    /// Frames are read one after the other, so a page of pictures stays small in memory.
    @discardableResult private func play(_ start:(@escaping CGImageSourceAnimationBlock)->OSStatus) -> Bool {
        run += 1
        runs = true
        let mine = run, still = KeyMotion.still
        return start { [weak self] _,image,stop in
            guard let self, mine == run else { stop.pointee = true; return }
            let first = picture.image == nil
            picture.image = UIImage(cgImage:image)
            if first, !still { picture.alpha = 0; KeyMotion.fade(0.2) { self.picture.alpha = 1 } }
            if still { stop.pointee = true }
        } == noErr
    }
    func stop() { load?.cancel(); run += 1; runs = false }
    override func prepareForReuse() { super.prepareForReuse(); clean("","GIF") }
    private var said = 0
    /// Words over the picture. Nil takes them away.
    func tell(_ text:String?,leaves:Bool = false) {
        said += 1
        let mine = said
        guard let text else { KeyMotion.fade(0.15) { self.word.alpha = 0 }; return }
        word.text = text
        KeyMotion.fade(0.12) { self.word.alpha = 1 }
        UIAccessibility.post(notification:.announcement,argument:text)
        guard leaves else { return }
        DispatchQueue.main.asyncAfter(deadline:.now() + 1.8) { [weak self] in guard let self, mine == said else { return }; KeyMotion.fade(0.3) { self.word.alpha = 0 } }
    }
    override var isHighlighted:Bool { didSet { KeyMotion.spring(isHighlighted ? 0.1 : 0.36,isHighlighted ? 0 : 0.3) { self.transform = self.isHighlighted ? CGAffineTransform(scaleX:0.95,y:0.95) : .identity } } }
}

/// Which GIFs the page shows. The words of a search stand in place of what is popular until they are taken away.
final class GifSources:UIView {
    var onPick:((GifPage.Shelf)->Void)?, onClear:(()->Void)?
    private let library = UIButton(type:.custom), own = UIButton(type:.custom), credit = UILabel()
    private var words = "", shelf = GifPage.Shelf.library
    override init(frame:CGRect) {
        super.init(frame:frame)
        for (button,id) in [(library,"gif.library"),(own,"gif.own")] {
            button.accessibilityIdentifier = id
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            addSubview(button)
        }
        library.addAction(UIAction { [weak self] _ in guard let self else { return }; shelf == .library && !words.isEmpty ? onClear?() : onPick?(.library) },for:.touchUpInside)
        own.addAction(UIAction { [weak self] _ in self?.onPick?(.own) },for:.touchUpInside)
        // GIPHY asks for its name wherever its pictures are shown.
        credit.text = "Powered by GIPHY"
        credit.font = .systemFont(ofSize:11.5,weight:.medium)
        credit.textColor = KeyInk.quiet
        credit.textAlignment = .right
        credit.adjustsFontSizeToFitWidth = true
        credit.minimumScaleFactor = 0.8
        credit.accessibilityIdentifier = "gif.credit"
        addSubview(credit)
    }
    required init?(coder:NSCoder) { fatalError() }
    func show(_ shelf:GifPage.Shelf,words:String,credited:Bool) {
        self.shelf = shelf
        self.words = words
        library.setTitle(words.isEmpty ? KeyWords.say("Trending") : words,for:.normal)
        library.setImage(words.isEmpty || shelf == .own ? nil : KeyGlyph.close.image(12,weight:2.2),for:.normal)
        library.accessibilityHint = words.isEmpty || shelf == .own ? nil : KeyWords.say("Shows what is popular again")
        own.setTitle(KeyWords.say("Yours"),for:.normal)
        credit.isHidden = !credited
        for (button,on) in [(library,shelf == .library),(own,shelf == .own)] {
            button.titleLabel?.font = .systemFont(ofSize:15,weight:on ? .semibold : .regular)
            button.setTitleColor(on ? KeyInk.text : KeyInk.quiet,for:.normal)
            button.tintColor = KeyInk.quiet
            button.accessibilityTraits = on ? [.button,.selected] : .button
        }
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft, high = bounds.height
        func place(_ view:UIView,_ x:CGFloat,_ width:CGFloat) { view.frame = CGRect(x:rtl ? bounds.width - x - width : x,y:0,width:width,height:high) }
        let credited:CGFloat = credit.isHidden ? 0 : min(96,credit.intrinsicContentSize.width)
        let last = own.worth + 16, close:CGFloat = library.image(for:.normal) == nil ? 0 : 18, first = min(library.worth + 16 + close,max(40,bounds.width - credited - last - 6))
        place(library,0,first)
        place(own,first,last)
        place(credit,bounds.width - credited,credited)
        // The small cross follows the words.
        library.semanticContentAttribute = rtl ? .forceLeftToRight : .forceRightToLeft
        library.configuration = nil
    }
}

import UIKit

/// All suggestions at once, for the scripts that have many.
final class CandidateGrid:UIView,UICollectionViewDataSource,UICollectionViewDelegateFlowLayout {
    var onPick:((Candidate)->Void)?
    private var items:[Candidate] = []
    private let list = UICollectionView(frame:.zero,collectionViewLayout:UICollectionViewFlowLayout())
    override init(frame:CGRect) {
        super.init(frame:frame)
        let flow = list.collectionViewLayout as! UICollectionViewFlowLayout
        flow.minimumInteritemSpacing = 2
        flow.minimumLineSpacing = 2
        flow.sectionInset = UIEdgeInsets(top:2,left:6,bottom:8,right:6)
        list.backgroundColor = .clear
        list.dataSource = self
        list.delegate = self
        list.register(GlyphCell.self,forCellWithReuseIdentifier:"cell")
        list.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        addSubview(list)
    }
    required init?(coder:NSCoder) { fatalError() }
    func show(_ items:[Candidate]) { self.items = items; list.reloadData(); list.setContentOffset(.zero,animated:false) }
    func collectionView(_ view:UICollectionView,numberOfItemsInSection section:Int) -> Int { items.count }
    func collectionView(_ view:UICollectionView,cellForItemAt path:IndexPath) -> UICollectionViewCell {
        let cell = view.dequeueReusableCell(withReuseIdentifier:"cell",for:path) as! GlyphCell
        cell.show(items[path.item].text,size:20)
        return cell
    }
    func collectionView(_ view:UICollectionView,layout:UICollectionViewLayout,sizeForItemAt path:IndexPath) -> CGSize {
        CGSize(width:min(view.bounds.width - 12,max(46,(items[path.item].text as NSString).size(withAttributes:[.font:UIFont.systemFont(ofSize:20)]).width + 24)),height:42)
    }
    func collectionView(_ view:UICollectionView,didSelectItemAt path:IndexPath) { onPick?(items[path.item]) }
}

private final class GlyphCell:UICollectionViewCell {
    private let label = UILabel()
    override init(frame:CGRect) {
        super.init(frame:frame)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.frame = contentView.bounds
        label.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        contentView.addSubview(label)
        contentView.layer.cornerRadius = 9
        contentView.layer.cornerCurve = .continuous
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder:NSCoder) { fatalError() }
    func show(_ text:String,size:CGFloat) { label.text = text; label.font = .systemFont(ofSize:size); label.textColor = KeyInk.text; accessibilityLabel = text }
    override var isHighlighted:Bool { didSet { KeyMotion.spring(isHighlighted ? 0.1 : 0.36,isHighlighted ? 0 : 0.4) { self.label.transform = self.isHighlighted ? CGAffineTransform(scaleX:1.14,y:1.14) : .identity }; contentView.backgroundColor = isHighlighted ? KeyInk.letter : .clear } }
}

/// What was copied, and the phrases someone saved in Settings.
final class ClipPage:UIView,UITableViewDataSource,UITableViewDelegate {
    var onPick:((String)->Void)?, onPaste:(()->Void)?, onLetters:(()->Void)?
    private let table = UITableView(frame:.zero,style:.plain)
    private let paste = UIButton(type:.system), home = UIButton(type:.system)
    private var rows:[(title:String?,text:String)] = []
    private let note = UILabel()
    override init(frame:CGRect) {
        super.init(frame:frame)
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 44
        table.separatorColor = KeyInk.line
        table.register(UITableViewCell.self,forCellReuseIdentifier:"row")
        var style = UIButton.Configuration.plain()
        style.title = KeyWords.say("Paste")
        style.baseForegroundColor = KeyInk.text
        paste.configuration = style
        paste.accessibilityIdentifier = "clips.paste"
        paste.addAction(UIAction { [weak self] _ in self?.onPaste?() },for:.touchUpInside)
        home.setTitle("ABC",for:.normal)
        home.titleLabel?.font = .systemFont(ofSize:16)
        home.setTitleColor(KeyInk.text,for:.normal)
        home.accessibilityLabel = KeyWords.say("Letters")
        home.accessibilityIdentifier = "clips.letters"
        home.addAction(UIAction { [weak self] _ in self?.onLetters?() },for:.touchUpInside)
        note.font = .systemFont(ofSize:15)
        note.textColor = KeyInk.quiet
        note.numberOfLines = 0
        note.textAlignment = .center
        for view in [table,note,paste,home] { addSubview(view) }
    }
    required init?(coder:NSCoder) { fatalError() }
    func fill(phrases:[KeyboardSettings.Phrase],clips:[String],access:Bool) {
        rows = phrases.map { ($0.shortcut.isEmpty ? nil : $0.shortcut,$0.text) } + clips.map { (nil,$0) }
        paste.isHidden = !access
        note.text = rows.isEmpty ? KeyWords.say(access ? "Save phrases in Veloxity, or paste what you copied last." : "Save phrases in Veloxity. Pasting from here needs Full Access.") : nil
        table.reloadData()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let bar:CGFloat = 42
        table.frame = CGRect(x:0,y:0,width:bounds.width,height:bounds.height - bar)
        note.frame = table.frame.insetBy(dx:36,dy:8)
        home.frame = CGRect(x:4,y:bounds.height - bar,width:54,height:bar)
        paste.sizeToFit()
        paste.frame = CGRect(x:bounds.width - paste.bounds.width - 8,y:bounds.height - bar,width:paste.bounds.width,height:bar)
    }
    func tableView(_ view:UITableView,numberOfRowsInSection section:Int) -> Int { rows.count }
    func tableView(_ view:UITableView,cellForRowAt path:IndexPath) -> UITableViewCell {
        let cell = view.dequeueReusableCell(withIdentifier:"row",for:path)
        var content = UIListContentConfiguration.valueCell()
        content.text = rows[path.row].text.replacingOccurrences(of:"\n",with:" ")
        content.secondaryText = rows[path.row].title
        content.textProperties.numberOfLines = 1
        content.textProperties.color = KeyInk.text
        cell.contentConfiguration = content
        cell.backgroundColor = .clear
        return cell
    }
    func tableView(_ view:UITableView,didSelectRowAt path:IndexPath) { view.deselectRow(at:path,animated:true); onPick?(rows[path.row].text) }
}

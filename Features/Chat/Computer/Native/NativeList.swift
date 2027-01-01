import SwiftUI
import UIKit

/// The lists of a program: a list, an outline, a table or a grid of files. Only the rows on the screen are asked for, and the
/// same few cells show all of them.
struct NativeList:View {
    let state:NativeState, id:String
    @ObservedObject private var box:NativeBox
    init(state:NativeState,id:String) { self.state = state; self.id = id; box = state.box(id) }
    var body:some View {
        ZStack {
            Rows(state:state,id:id,stamp:box.count,table:state.plan.tables.first { $0.id == id })
            if (state.program.rows[id]?.total ?? state[id]?.total ?? 0) == 0 { NativeEmpty(state:state,id:id) }
        }
        .accessibilityIdentifier("native.list")
    }

    private struct Rows:UIViewRepresentable {
        let state:NativeState, id:String, stamp:Int, table:NativePlan.Table?
        func makeCoordinator() -> NativeRows { NativeRows(state,id) }
        func makeUIView(context:Context) -> NativeHost { NativeHost(context.coordinator.view) }
        func updateUIView(_ view:NativeHost,context:Context) { context.coordinator.measure = context.environment.kit; context.coordinator.show(table) }
        static func dismantleUIView(_ view:NativeHost,coordinator:NativeRows) { coordinator.end() }
    }
}

@MainActor final class NativeRows:NSObject,UICollectionViewDataSource,UICollectionViewDelegate,UICollectionViewDataSourcePrefetching,UIGestureRecognizerDelegate {
    /// Remembers what touched last. A mouse chooses with one click and opens with two, a finger does it with one.
    final class Board:UICollectionView {
        var pointer = false, taps = 1
        override func touchesShouldBegin(_ touches:Set<UITouch>,with event:UIEvent?,in view:UIView) -> Bool {
            if let touch = touches.first { pointer = touch.type == .indirectPointer; taps = touch.tapCount }
            return super.touchesShouldBegin(touches,with:event,in:view)
        }
    }
    enum Look:Equatable { case rows, grid, table }
    let state:NativeState, id:String, view:Board
    private var look = Look.rows, table:NativePlan.Table?, shown:[Int:PartRow] = [:], total = 0, columns:[PartColumn] = [], seen = 0..<0
    private var icons:NSObjectProtocol?, call:KitMenuCall?, widths:[Int:CGFloat] = [:], swiping:(cell:UICollectionViewCell,act:String?,x:CGFloat)?
    var measure = KitMeasure() { didSet { if measure != oldValue, oldValue.density != measure.density, view.numberOfSections > 0 { view.collectionViewLayout.invalidateLayout(); paint(view.indexPathsForVisibleItems) } } }

    init(_ state:NativeState,_ id:String) {
        self.state = state; self.id = id
        view = Board(frame:.zero,collectionViewLayout:UICollectionViewFlowLayout())
        super.init()
        view.backgroundColor = .clear; view.unveiled(); view.dataSource = self; view.delegate = self; view.prefetchDataSource = self; view.alwaysBounceVertical = true; view.keyboardDismissMode = .onDrag; view.selfSizingInvalidation = .enabledIncludingConstraints
        view.register(NativeCell.self,forCellWithReuseIdentifier:"row"); view.register(NativeTile.self,forCellWithReuseIdentifier:"tile"); view.register(NativeHead.self,forSupplementaryViewOfKind:"head",withReuseIdentifier:"head")
        // The app's own menu, for a finger that stays, the second button of a mouse and a Pencil.
        let call = KitMenuCall(view); self.call = call
        call.ask = { [weak self] at in
            guard let self else { return nil }
            let path = view.indexPathForItem(at:at), key = path.flatMap { self.shown[$0.item]?.key }, state = state, id = id
            guard key != nil || path == nil else { return nil }
            if key != nil, state.press(hold:self.select(path)) { return nil }
            let from = path.flatMap { self.view.layoutAttributesForItem(at:$0)?.frame }.map { frame in frame.width > 320 ? CGRect(x:at.x - 1,y:frame.minY,width:2,height:frame.height) : frame } ?? CGRect(x:at.x - 1,y:at.y - 1,width:2,height:2)
            return (from,{ await NativeMenus.context(state,onItem:key != nil) { $0.menu(id,key:key) } })
        }
        call.ended = { [weak state] in state?.closeMenu() }
        let pull = UIPanGestureRecognizer(target:self,action:#selector(pull(_:))); pull.delegate = self; view.addGestureRecognizer(pull)
        let twice = UITapGestureRecognizer(target:self,action:#selector(twice(_:))); twice.numberOfTapsRequired = 2; twice.cancelsTouchesInView = false; twice.delegate = self; view.addGestureRecognizer(twice)
        icons = NotificationCenter.default.addObserver(forName:NativeIcons.ready,object:nil,queue:.main) { [weak self] note in
            guard let name = note.object as? String else { return }
            MainActor.assumeIsolated { self?.pictured(name) }
        }
    }
    func end() { if let icons { NotificationCenter.default.removeObserver(icons) }; icons = nil }
    private func pictured(_ name:String) { paint(view.indexPathsForVisibleItems.filter { shown[$0.item]?.icon == name || shown[$0.item]?.cells.contains(name) == true }) }
    private func paint(_ paths:[IndexPath]) { for path in paths { if let cell = view.cellForItem(at:path) { fill(cell,path.item) } } }

    func show(_ next:NativePlan.Table?) {
        guard let node = state[id] else { return }
        table = next
        let want:Look = node.kind == .icons ? .grid : node.cols.count > 1 && next?.asRows == false ? .table : .rows
        if want != look || columns != node.cols || view.numberOfSections == 0 || !(view.collectionViewLayout is UICollectionViewCompositionalLayout) { look = want; columns = node.cols; view.setCollectionViewLayout(layout(),animated:false); shown = [:]; total = -1 }
        let rows = state.program.rows[id], count = rows?.total ?? node.total ?? 0, old = shown
        shown = rows?.items ?? [:]
        if count != total {
            total = count; seen = 0..<0; view.reloadData(); view.layoutIfNeeded()
        } else { paint(view.indexPathsForVisibleItems.filter { old[$0.item] != shown[$0.item] }) }
        ask()
    }
    /// What is on the screen and a page of it to each side.
    private func ask() {
        guard total > 0 else { return }
        let paths = view.indexPathsForVisibleItems.map(\.item), low = paths.min() ?? 0, high = min(total,(paths.max() ?? 30) + 1), page = max(24,high - low)
        guard seen.isEmpty || low < seen.lowerBound || high > seen.upperBound else { return }
        seen = max(0,low - page)..<min(total,high + page); state.program.need(rows:seen,of:id)
    }
    func scrollViewDidScroll(_ view:UIScrollView) { ask() }
    func collectionView(_ view:UICollectionView,prefetchItemsAt paths:[IndexPath]) { ask() }

    // MARK: How it lies

    private func layout() -> UICollectionViewLayout {
        if look == .grid {
            return UICollectionViewCompositionalLayout { _,room in
                let large = room.traitCollection.preferredContentSizeCategory.isAccessibilityCategory, each:CGFloat = large ? 150 : 104
                let count = max(2,Int((room.container.effectiveContentSize.width - 16) / each)), high = NSCollectionLayoutDimension.estimated(large ? 160 : 112)
                let item = NSCollectionLayoutItem(layoutSize:.init(widthDimension:.fractionalWidth(1 / CGFloat(count)),heightDimension:high))
                let line = NSCollectionLayoutGroup.horizontal(layoutSize:.init(widthDimension:.fractionalWidth(1),heightDimension:high),subitems:Array(repeating:item,count:count))
                let part = NSCollectionLayoutSection(group:line); part.contentInsets = .init(top:10,leading:8,bottom:24,trailing:8); part.interGroupSpacing = 6; return part
            }
        }
        var config = UICollectionLayoutListConfiguration(appearance:.plain); config.backgroundColor = .clear; config.showsSeparators = false
        return UICollectionViewCompositionalLayout { [weak self] _,room in
            let part = NSCollectionLayoutSection.list(using:config,layoutEnvironment:room); part.contentInsets.bottom = 24
            if self?.look == .table {
                let head = NSCollectionLayoutBoundarySupplementaryItem(layoutSize:.init(widthDimension:.fractionalWidth(1),heightDimension:.estimated(36)),elementKind:"head",alignment:.top); head.pinToVisibleBounds = true
                part.boundarySupplementaryItems = [head]
            }
            return part
        }
    }
    func numberOfSections(in view:UICollectionView) -> Int { 1 }
    func collectionView(_ view:UICollectionView,numberOfItemsInSection section:Int) -> Int { max(0,total) }
    func collectionView(_ view:UICollectionView,viewForSupplementaryElementOfKind kind:String,at path:IndexPath) -> UICollectionReusableView {
        let head = view.dequeueReusableSupplementaryView(ofKind:kind,withReuseIdentifier:"head",for:path) as! NativeHead
        head.show(columns.map(\.name),shares(),state[id]?.n,widths,sort:{ [weak self] at in guard let self else { return }; TouchFeedback.shared.play(.detent); state.program.sort(id,column:at) },size:{ [weak self] at,wide in guard let self else { return }; widths[at] = wide; paint(view.indexPathsForVisibleItems) }); return head
    }
    func collectionView(_ view:UICollectionView,cellForItemAt path:IndexPath) -> UICollectionViewCell {
        let cell = view.dequeueReusableCell(withReuseIdentifier:look == .grid ? "tile" : "row",for:path); fill(cell,path.item); return cell
    }
    /// The name gets the most room, a number gets little.
    private func shares() -> [CGFloat] {
        columns.indices.map { at in columns[at].kind == .text ? at == table?.title ? 2.4 : 1 : 0 }
    }
    /// What a picture in a column is called. Without a name for the row it is the first of them.
    private func picture(_ row:PartRow) -> UIImage? {
        let name = !row.icon.isEmpty ? row.icon : columns.indices.first { columns[$0].kind == .icon && $0 < row.cells.count && !row.cells[$0].isEmpty }.map { row.cells[$0] } ?? ""
        return NativeIcons.shared.image(name,state.link)
    }
    private func title(_ row:PartRow) -> Int { table?.title ?? columns.firstIndex { $0.kind == .text } ?? 0 }
    private func fill(_ cell:UICollectionViewCell,_ at:Int) {
        guard let row = shown[at] else { (cell as? NativeCell)?.wait(); (cell as? NativeTile)?.show("",nil,false); return }
        let first = title(row), name = first < row.cells.count ? row.cells[first] : row.cells.first ?? ""
        if let tile = cell as? NativeTile { tile.show(name,picture(row),row.on) }
        guard let cell = cell as? NativeCell else { return }
        cell.measure = measure
        // The places of a file manager come with pictures it does not name.
        let picture = picture(row) ?? (state.role == .files && state.plan.sidebar.contains(id) && !name.isEmpty ? glyph(row.key == "0" ? "house" : "folder",withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.regular)) : nil)
        cell.turn = row.kids ? { [weak self] in guard let self else { return }; TouchFeedback.shared.play(.detent); state.program.expand(id,key:row.key,on:!row.open) } : nil
        cell.check = row.check == nil ? nil : { [weak self] in guard let self else { return }; TouchFeedback.shared.play(.detent); state.program.check(id,key:row.key,column:columns.firstIndex { $0.kind == .check }) }
        if look == .table { cell.show(row,columns,shares(),picture,widths) }
        else { cell.show(row,name,columns.indices.filter { $0 != first && columns[$0].kind == .text && $0 < row.cells.count && !row.cells[$0].isEmpty }.map { row.cells[$0] }.joined(separator:"  "),picture) }
    }

    // MARK: What a hand does

    func collectionView(_ view:UICollectionView,didSelectItemAt path:IndexPath) {
        view.deselectItem(at:path,animated:false)
        guard let row = shown[path.item] else { return }
        let program = state.program, board = self.view
        // A finger opens a file. In any other list it chooses first, and opens what is chosen already.
        if board.pointer ? board.taps > 1 : state.role == .files || row.on && state[id]?.kind != .list { program.open(id,key:row.key) } else {
            program.select(id,key:row.key,add:board.pointer && (state[id]?.many ?? false) && board.held); TouchFeedback.shared.play(.traitTick)
        }
        if state.compact, state.plan.sidebar.contains(id) { state.level = .content }
    }
    @discardableResult private func select(_ path:IndexPath?) -> Bool { guard let path, let row = shown[path.item] else { return false }; if !row.on { state.program.select(id,key:row.key) }; return true }

    // MARK: Pulled aside, and tapped twice

    /// What a pull to one side does: what somebody chose for it, or throwing away where the program has that in its own menus.
    private func deed(_ leading:Bool) -> (key:String,node:PartNode)? {
        let taste = state.taste, wish = leading ? taste.swipeLeading : taste.swipeTrailing
        if let wish, let id = state.id(wish), let node = state[id] { return (id,node) }
        guard !leading, state.role == .files, !state.plan.sidebar.contains(id), let node = state.item("delete") else { return nil }
        return (node.id,node)
    }
    @objc private func pull(_ pan:UIPanGestureRecognizer) {
        let at = pan.location(in:view), sign:CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1, x = pan.translation(in:view).x * sign
        switch pan.state {
        case .began: if let path = view.indexPathForItem(at:at), let cell = view.cellForItem(at:path), select(path) { swiping = (cell,nil,0) }
        case .changed:
            guard var now = swiping, let deed = deed(x > 0) else { return }
            let reach = min(abs(x),120) + max(0,abs(x) - 120) * 0.2, ready = abs(x) > 96
            if ready != (now.act != nil) { TouchFeedback.shared.play(ready ? .traitSnap : .traitRelease) }
            now.act = ready ? deed.key : nil; now.x = x; swiping = now
            (now.cell as? NativeCell)?.slide((x > 0 ? 1 : -1) * reach * sign,state.icon(deed.node) ?? "command.any",state.title(deed.node),deed.node.danger || CommandSense.read(deed.node)?.destroys == true,ready)
        case .ended:
            if let act = swiping?.act { TouchFeedback.shared.play(.delete); state.program.press(act) }
            fallthrough
        default: (swiping?.cell as? NativeCell)?.slide(0,"","",false,false); swiping = nil
        }
    }
    @objc private func twice(_ tap:UITapGestureRecognizer) { if select(view.indexPathForItem(at:tap.location(in:view))) { state.press(key:state.taste.twice) } }
    func gestureRecognizerShouldBegin(_ one:UIGestureRecognizer) -> Bool {
        if one is UITapGestureRecognizer { return state.taste.twice != nil }
        guard let pan = one as? UIPanGestureRecognizer, look == .rows, let path = view.indexPathForItem(at:pan.location(in:view)), shown[path.item] != nil else { return false }
        let speed = pan.velocity(in:view); return abs(speed.x) > abs(speed.y) * 1.6 && deed(speed.x > 0) != nil
    }
    func gestureRecognizer(_ one:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool { one is UITapGestureRecognizer }
}
/// The list and its bar.
final class NativeHost:UIView {
    private let list:UICollectionView, bar:KitScroller
    init(_ list:UICollectionView) { self.list = list; bar = KitScroller(list); super.init(frame:.zero); addSubview(list); addSubview(bar) }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() { super.layoutSubviews(); list.frame = bounds; bar.frame = CGRect(x:effectiveUserInterfaceLayoutDirection == .rightToLeft ? 0 : bounds.width - 20,y:0,width:20,height:bounds.height) }
}
extension NativeRows.Board { var held:Bool { panGestureRecognizer.modifierFlags.contains(.command) || panGestureRecognizer.modifierFlags.contains(.shift) } }

/// One row, with a picture, a name and what else is known about it, or with a column for each.
final class NativeCell:UICollectionViewListCell {
    private let icon = UIImageView(), fold = UIButton(type:.system), mark = UIButton(type:.system), title = UILabel(), detail = UILabel(), bar = NativeBar(), line = UIStackView(), words = UIStackView(), fields = UIStackView()
    private var labels:[UILabel] = [], widths:[NSLayoutConstraint] = [], sizes:[Int:CGFloat] = [:], indent:NSLayoutConstraint!, face:NSLayoutConstraint!, low:NSLayoutConstraint!
    var turn:(()->Void)?, check:(()->Void)?, measure = KitMeasure()
    private let deed = UIImageView(), under = UIView()
    override init(frame:CGRect) {
        super.init(frame:frame)
        title.font = .face(forTextStyle:.body); title.textColor = TideTheme.ink.color; title.numberOfLines = 2; title.lineBreakMode = .byTruncatingMiddle
        detail.font = .face(forTextStyle:.footnote); detail.textColor = TideTheme.secondary.color; detail.numberOfLines = 1
        for one in [title,detail] { one.adjustsFontForContentSizeCategory = true }
        icon.contentMode = .scaleAspectFit; icon.tintColor = TideTheme.ink.color; bar.heightAnchor.constraint(equalToConstant:6).isActive = true
        fold.tintColor = TideTheme.secondary.color; mark.tintColor = TideTheme.controlAccent.color
        fold.addAction(UIAction { [weak self] _ in self?.turn?() },for:.touchUpInside); mark.addAction(UIAction { [weak self] _ in self?.check?() },for:.touchUpInside)
        words.axis = .vertical; words.spacing = 2; for one in [title,detail,bar] as [UIView] { words.addArrangedSubview(one) }
        fields.axis = .horizontal; fields.spacing = 12; fields.alignment = .firstBaseline
        line.axis = .horizontal; line.alignment = .center; line.spacing = 10; for one in [fold,mark,icon,words,fields] as [UIView] { line.addArrangedSubview(one) }
        line.translatesAutoresizingMaskIntoConstraints = false; contentView.addSubview(line)
        indent = line.leadingAnchor.constraint(equalTo:contentView.leadingAnchor,constant:16); face = icon.widthAnchor.constraint(equalToConstant:28)
        low = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant:52); low.priority = .init(999)
        NSLayoutConstraint.activate([indent,low,face,icon.heightAnchor.constraint(equalTo:icon.widthAnchor),line.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-16),line.topAnchor.constraint(greaterThanOrEqualTo:contentView.topAnchor,constant:8),
                                     line.centerYAnchor.constraint(equalTo:contentView.centerYAnchor),fold.widthAnchor.constraint(equalToConstant:32),fold.heightAnchor.constraint(equalToConstant:44),mark.widthAnchor.constraint(equalToConstant:32),mark.heightAnchor.constraint(equalToConstant:44)])
    }
    required init?(coder:NSCoder) { fatalError() }
    func wait() { turn = nil; check = nil; for one in [fold,mark,icon,fields,detail,bar] as [UIView] { one.isHidden = true }; words.isHidden = false; title.text = " "; paint(false); accessibilityLabel = nil }
    private func common(_ row:PartRow,_ image:UIImage?) {
        indent.constant = 16 + CGFloat(min(8,row.deep)) * 20
        icon.image = image; icon.isHidden = image == nil && row.icon.isEmpty
        fold.isHidden = !row.kids && row.deep == 0; fold.alpha = row.kids ? 1 : 0; fold.isUserInteractionEnabled = row.kids
        fold.setImage(glyph(row.open ? "chevron.down" : "chevron.forward",withConfiguration:UIImage.SymbolConfiguration(pointSize:13,weight:.semibold)),for:.normal)
        mark.isHidden = row.check == nil; mark.setImage(glyph(row.check == true ? "checkmark.square.fill" : "square",withConfiguration:UIImage.SymbolConfiguration(pointSize:20,weight:.regular)),for:.normal)
        bar.isHidden = row.v == nil; if let v = row.v { bar.share = CGFloat(v > 1 ? v / 100 : v) }
        // A line between two groups is a row without words.
        let bare = row.cells.allSatisfy { $0.trimmingCharacters(in:.whitespaces).isEmpty } && row.icon.isEmpty && row.check == nil && row.v == nil; low.constant = bare ? 14 : measure.hit + 4; line.isHidden = bare; isUserInteractionEnabled = !bare
        paint(row.on)
        isAccessibilityElement = true; accessibilityTraits = row.on ? [.button,.selected] : .button; accessibilityLabel = row.cells.filter { !$0.isEmpty && $0 != row.icon }.joined(separator:", ")
        accessibilityValue = row.check.map { ComputerAgent.say($0 ? "On" : "Off") }
        accessibilityCustomActions = [row.kids ? UIAccessibilityCustomAction(name:ComputerAgent.say(row.open ? "Fold up" : "Unfold")) { [weak self] _ in self?.turn?(); return true } : nil,row.check != nil ? UIAccessibilityCustomAction(name:ComputerAgent.say("Change the check mark")) { [weak self] _ in self?.check?(); return true } : nil].compactMap { $0 }
    }
    func show(_ row:PartRow,_ name:String,_ more:String,_ image:UIImage?) {
        common(row,image); face.constant = 28; words.isHidden = false; fields.isHidden = true
        title.text = name; detail.text = more; detail.isHidden = more.isEmpty
    }
    /// Goes along with the finger and shows below itself what letting go does.
    func slide(_ x:CGFloat,_ icon:String,_ name:String,_ danger:Bool,_ ready:Bool) {
        if x == 0 {
            UIView.animate(withDuration:0.34,delay:0,usingSpringWithDamping:0.86,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState]) { self.line.transform = .identity; self.under.alpha = 0 } completion:{ _ in if self.line.transform.isIdentity { self.under.removeFromSuperview() } }
            return
        }
        if under.superview == nil { under.addSubview(deed); contentView.insertSubview(under,at:0); under.layer.cornerCurve = .continuous; deed.contentMode = .center }
        let wide = max(0,abs(x) - 8), high = bounds.height - 8
        under.alpha = min(1,wide / 40); under.frame = CGRect(x:x > 0 ? 6 : bounds.width - wide - 6,y:4,width:wide,height:high); under.layer.cornerRadius = min(high,wide) / 2
        under.backgroundColor = (danger ? UIColor.systemRed : TideTheme.controlAccent.color).withAlphaComponent(ready ? 1 : 0.55); deed.image = glyph(icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:18,weight:.medium)); deed.tintColor = danger ? .white : TideTheme.onAccent; deed.frame = under.bounds; deed.transform = ready ? CGAffineTransform(scaleX:1.15,y:1.15) : .identity
        line.transform = CGAffineTransform(translationX:x,y:0); accessibilityHint = name
    }
    func show(_ row:PartRow,_ columns:[PartColumn],_ shares:[CGFloat],_ image:UIImage?,_ wide:[Int:CGFloat]) {
        common(row,image); face.constant = 22; words.isHidden = row.v == nil; title.text = nil; detail.isHidden = true; fields.isHidden = false
        let wanted = columns.indices.filter { shares[$0] > 0 }
        if labels.count != wanted.count || wide != sizes {
            sizes = wide
            for one in labels { one.removeFromSuperview() }; NSLayoutConstraint.deactivate(widths); widths = []
            labels = wanted.map { _ in let one = UILabel(); one.font = .face(forTextStyle:.subheadline); one.adjustsFontForContentSizeCategory = true; one.lineBreakMode = .byTruncatingTail; fields.addArrangedSubview(one); return one }
            if let first = labels.first { widths = zip(labels,wanted).dropFirst().map { label,at in wide[at].map { label.widthAnchor.constraint(equalToConstant:$0) } ?? label.widthAnchor.constraint(equalTo:first.widthAnchor,multiplier:shares[at] / shares[wanted[0]]) }; for one in widths { one.priority = .init(990) }; NSLayoutConstraint.activate(widths) }
        }
        for (label,at) in zip(labels,wanted) { label.text = at < row.cells.count ? row.cells[at] : ""; label.textColor = shares[at] > 1 ? TideTheme.ink.color : TideTheme.secondary.color }
    }
    private func paint(_ on:Bool) {
        var back = UIBackgroundConfiguration.listCell(); back.backgroundColor = on ? TideTheme.controlAccent.color.withAlphaComponent(0.16) : .clear; back.cornerRadius = on ? 12 : 0; back.backgroundInsets = .init(top:2,leading:8,bottom:2,trailing:8)
        backgroundConfiguration = back
    }
}
/// How far something is, in a row.
private final class NativeBar:UIView {
    private let fill = UIView()
    var share:CGFloat = 0 { didSet { setNeedsLayout() } }
    override init(frame:CGRect) { super.init(frame:frame); backgroundColor = TideTheme.ink.color.withAlphaComponent(0.13); fill.backgroundColor = TideTheme.controlAccent.color; addSubview(fill); layer.cornerRadius = 3; fill.layer.cornerRadius = 3 }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() { super.layoutSubviews(); let wide = bounds.width * min(1,max(0,share)); fill.frame = CGRect(x:effectiveUserInterfaceLayoutDirection == .rightToLeft ? bounds.width - wide : 0,y:0,width:wide,height:bounds.height) }
}
/// The names of the columns. A tap sorts by one, and its edge can be pulled.
final class NativeHead:UICollectionReusableView {
    private let line = UIStackView()
    private var size:((Int,CGFloat)->Void)?, from:CGFloat = 0
    override init(frame:CGRect) {
        super.init(frame:frame); backgroundColor = TideTheme.paper.color.withAlphaComponent(0.96)
        line.axis = .horizontal; line.spacing = 12; line.translatesAutoresizingMaskIntoConstraints = false; addSubview(line)
        NSLayoutConstraint.activate([line.leadingAnchor.constraint(equalTo:leadingAnchor,constant:48),line.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-16),line.topAnchor.constraint(equalTo:topAnchor),line.bottomAnchor.constraint(equalTo:bottomAnchor),line.heightAnchor.constraint(greaterThanOrEqualToConstant:36)])
    }
    required init?(coder:NSCoder) { fatalError() }
    private final class Name:UILabel { var at = 0; var press:(()->Void)?; override func accessibilityActivate() -> Bool { press?(); return true } }
    func show(_ names:[String],_ shares:[CGFloat],_ sorted:Int?,_ wide:[Int:CGFloat],sort:@escaping (Int)->Void,size:@escaping (Int,CGFloat)->Void) {
        self.size = size
        for one in line.arrangedSubviews { one.removeFromSuperview() }
        var first:(UILabel,CGFloat)?
        for (at,(name,share)) in zip(names,shares).enumerated() where share > 0 {
            let label = Name(); label.at = at; label.text = name; label.font = .face(forTextStyle:.footnote); label.adjustsFontForContentSizeCategory = true; label.textColor = TideTheme.secondary.color; label.isUserInteractionEnabled = true; label.accessibilityTraits = .button; label.press = { sort(at) }; line.addArrangedSubview(label)
            label.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(tap(_:))))
            if let first {
                let long = wide[at].map { label.widthAnchor.constraint(equalToConstant:$0) } ?? label.widthAnchor.constraint(equalTo:first.0.widthAnchor,multiplier:share / first.1); long.priority = .init(990); long.isActive = true
                let grip = UIView(); grip.translatesAutoresizingMaskIntoConstraints = false; label.addSubview(grip); label.clipsToBounds = false
                let mark = UIView(); mark.backgroundColor = TideTheme.line.color; mark.layer.cornerRadius = 1; mark.translatesAutoresizingMaskIntoConstraints = false; grip.addSubview(mark)
                NSLayoutConstraint.activate([grip.leadingAnchor.constraint(equalTo:label.leadingAnchor,constant:-20),grip.widthAnchor.constraint(equalToConstant:28),grip.topAnchor.constraint(equalTo:label.topAnchor),grip.bottomAnchor.constraint(equalTo:label.bottomAnchor),mark.widthAnchor.constraint(equalToConstant:2),mark.heightAnchor.constraint(equalToConstant:14),mark.centerXAnchor.constraint(equalTo:grip.centerXAnchor),mark.centerYAnchor.constraint(equalTo:grip.centerYAnchor)])
                grip.addGestureRecognizer(UIPanGestureRecognizer(target:self,action:#selector(pull(_:))))
            } else { first = (label,share) }
        }
    }
    @objc private func tap(_ tap:UITapGestureRecognizer) { (tap.view as? Name)?.press?() }
    @objc private func pull(_ pan:UIPanGestureRecognizer) {
        guard let label = pan.view?.superview as? Name else { return }
        if pan.state == .began { from = label.bounds.width; TouchFeedback.shared.play(.traitTick) }
        let next = min(420,max(48,from - pan.translation(in:self).x * (effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1)))
        for one in label.constraints where one.firstAttribute == .width && one.secondItem == nil && one.firstItem === label { one.constant = next }
        if pan.state == .ended { size?(label.at,next) }
    }
}
/// Nothing is in a list, and why.
private struct NativeEmpty:View {
    let state:NativeState, id:String
    var body:some View {
        let find = state.plan.find.contains { !(state.program.texts[$0]?.text ?? state[$0]?.text ?? "").isEmpty }
        VStack(spacing:10) {
            Mark(name:find ? "magnifyingglass" : "tray",size:30).foregroundStyle(SheetKit.soft)
            Text(ComputerAgent.say(find ? "Nothing matches what you looked for" : "This list is empty")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft)
        }.padding(24).allowsHitTesting(false)
    }
}
/// A file in a grid.
final class NativeTile:UICollectionViewCell {
    private let icon = UIImageView(), name = UILabel()
    override init(frame:CGRect) {
        super.init(frame:frame)
        contentView.layer.cornerRadius = 14; contentView.layer.cornerCurve = .continuous
        icon.contentMode = .scaleAspectFit; name.font = .face(forTextStyle:.footnote); name.adjustsFontForContentSizeCategory = true; name.textAlignment = .center; name.numberOfLines = 2; name.textColor = TideTheme.ink.color; name.lineBreakMode = .byTruncatingMiddle
        for one in [icon,name] as [UIView] { one.translatesAutoresizingMaskIntoConstraints = false; contentView.addSubview(one) }
        NSLayoutConstraint.activate([icon.topAnchor.constraint(equalTo:contentView.topAnchor,constant:10),icon.centerXAnchor.constraint(equalTo:contentView.centerXAnchor),icon.widthAnchor.constraint(equalToConstant:52),icon.heightAnchor.constraint(equalToConstant:52),
                                     name.topAnchor.constraint(equalTo:icon.bottomAnchor,constant:6),name.leadingAnchor.constraint(equalTo:contentView.leadingAnchor,constant:4),name.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-4),name.bottomAnchor.constraint(lessThanOrEqualTo:contentView.bottomAnchor,constant:-8)])
        isAccessibilityElement = true
    }
    required init?(coder:NSCoder) { fatalError() }
    func show(_ text:String,_ image:UIImage?,_ on:Bool) {
        name.text = text; icon.image = image; contentView.backgroundColor = on ? TideTheme.controlAccent.color.withAlphaComponent(0.18) : .clear
        accessibilityLabel = text; accessibilityTraits = on ? [.button,.selected] : .button
    }
    override var isHighlighted:Bool { didSet { UIView.animate(withDuration:0.12) { self.contentView.alpha = self.isHighlighted ? 0.6 : 1 } } }
}

extension UIScrollView {
    /// In a window of a program nothing blurs at the edges by itself, and no bar of the device reaches in. While the window stands
    /// small at the side the system would take the whole list for its edge.
    func unveiled() {
        contentInsetAdjustmentBehavior = .never
        for edge in [topEdgeEffect,leftEdgeEffect,bottomEdgeEffect,rightEdgeEffect] { edge.isHidden = true }
    }
}

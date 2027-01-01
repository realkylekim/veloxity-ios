import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The files themselves, as pictures beside each other, as lines, or as one large picture with the others below it. A few cells
/// show all of them, however many there are.
struct FilesBoard:UIViewRepresentable {
    @ObservedObject var model:FilesModel
    let view:FilesModel.View, items:[GuestItem], kit:KitMeasure
    /// Another folder in a column, which only shows what is in it.
    var chosen:Set<String>, tap:((GuestItem)->Void)? = nil
    func makeCoordinator() -> Host { Host(model) }
    func makeUIView(context:Context) -> NativeHost { context.coordinator.view }
    func updateUIView(_ view:NativeHost,context:Context) { context.coordinator.show(self) }

    @MainActor final class Host:NSObject,UICollectionViewDelegate,UICollectionViewDragDelegate,UICollectionViewDropDelegate,UIGestureRecognizerDelegate {
        let model:FilesModel, list:NativeRows.Board, view:NativeHost
        private var data:UICollectionViewDiffableDataSource<Int,String>!, items:[String:GuestItem] = [:], ids:[String] = [], look:FilesModel.View?, kit = KitMeasure(), tap:((GuestItem)->Void)?, chosen:Set<String> = [], renaming:String?, call:KitMenuCall?
        private var band:UIView?, from = CGPoint.zero, had:Set<String> = [], twice:(id:String,time:Date)?
        init(_ model:FilesModel) {
            self.model = model; list = NativeRows.Board(frame:.zero,collectionViewLayout:UICollectionViewFlowLayout()); view = NativeHost(list); super.init()
            list.backgroundColor = .clear; list.unveiled(); list.alwaysBounceVertical = true; list.keyboardDismissMode = .onDrag; list.delegate = self; list.dragDelegate = self; list.dropDelegate = self; list.dragInteractionEnabled = true; list.accessibilityIdentifier = "files.board"
            let tile = UICollectionView.CellRegistration<FileTile,String> { [weak self] cell,_,id in self?.fill(cell,id) }, line = UICollectionView.CellRegistration<FileLine,String> { [weak self] cell,_,id in self?.fill(cell,id) }
            data = UICollectionViewDiffableDataSource(collectionView:list) { [weak self] view,path,id in self?.look == .grid || self?.look == .gallery ? view.dequeueConfiguredReusableCell(using:tile,for:path,item:id) : view.dequeueConfiguredReusableCell(using:line,for:path,item:id) }
            let call = KitMenuCall(list); self.call = call
            call.ask = { [weak self] at in
                guard let self, self.tap == nil || self.list.indexPathForItem(at:at) != nil else { return nil }
                let path = list.indexPathForItem(at:at), id = path.flatMap { self.data.itemIdentifier(for:$0) }
                if let id, !model.chosen.contains(id) { model.chosen = [id] } else if id == nil { model.chosen = [] }
                let frame = path.flatMap { self.list.layoutAttributesForItem(at:$0)?.frame }.map { $0.width > 320 ? CGRect(x:at.x - 1,y:$0.minY,width:2,height:$0.height) : $0 } ?? CGRect(x:at.x - 1,y:at.y - 1,width:2,height:2)
                return (frame,{ FilesMenu.page(model) })
            }
            let pull = UIPanGestureRecognizer(target:self,action:#selector(pull(_:))); pull.allowedTouchTypes = [UITouch.TouchType.indirectPointer.rawValue as NSNumber]; pull.delegate = self; list.addGestureRecognizer(pull)
        }
        func show(_ next:FilesBoard) {
            tap = next.tap; let fresh = look != next.view || kit != next.kit
            let old = items; items = Dictionary(next.items.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
            if fresh { look = next.view; kit = next.kit; list.alwaysBounceVertical = next.view != .gallery; list.setCollectionViewLayout(layout(),animated:false) }
            let was = chosen, named = renaming; chosen = next.chosen; renaming = model.renaming
            var seen:Set<String> = []; let want = next.items.map(\.id).filter { seen.insert($0).inserted }
            if want != ids || fresh {
                let moves = !fresh && !ids.isEmpty && !want.isEmpty && want.count < 400 && !UIAccessibility.isReduceMotionEnabled; ids = want
                var shot = NSDiffableDataSourceSnapshot<Int,String>(); shot.appendSections([0]); shot.appendItems(want)
                if fresh { data.applySnapshotUsingReloadData(shot) } else { data.apply(shot,animatingDifferences:moves) }
            }
            let news = Set(want.filter { old[$0] != items[$0] }).union(was.symmetricDifference(chosen)).union([named,renaming].compactMap { $0 })
            if !news.isEmpty { for path in list.indexPathsForVisibleItems { if let id = data.itemIdentifier(for:path), news.contains(id), let cell = list.cellForItem(at:path) { fill(cell,id) } } }
            if let id = renaming, id != named, let path = data.indexPath(for:id) { list.scrollToItem(at:path,at:look == .gallery ? .centeredHorizontally : .centeredVertically,animated:false); list.layoutIfNeeded(); (list.cellForItem(at:path) as? FileFace)?.write() }
        }
        private func fill(_ cell:UICollectionViewCell,_ id:String) {
            guard let item = items[id], let face = cell as? FileFace else { return }
            face.show(item,on:chosen.contains(id),picking:model.picking && tap == nil,faint:model.held?.cut == true && item.path.map { model.held!.paths.contains($0) } == true,kit:kit,model:model,writes:renaming == id)
        }
        private func layout() -> UICollectionViewLayout {
            let look = look, kit = kit
            if look == .gallery {
                return UICollectionViewCompositionalLayout { _,_ in
                    let size = NSCollectionLayoutSize(widthDimension:.absolute(104),heightDimension:.fractionalHeight(1)), item = NSCollectionLayoutItem(layoutSize:size), part = NSCollectionLayoutSection(group:.horizontal(layoutSize:size,subitems:[item]))
                    part.orthogonalScrollingBehavior = .continuous; part.contentInsets = .init(top:4,leading:14,bottom:4,trailing:14); return part
                }
            }
            if look == .grid {
                return UICollectionViewCompositionalLayout { _,room in
                    let large = room.traitCollection.preferredContentSizeCategory.isAccessibilityCategory, each = kit.tile * (large ? 1.4 : 1), wide = room.container.effectiveContentSize.width - kit.side * 2
                    let count = max(2,Int((wide + kit.gap) / (each + kit.gap))), high = NSCollectionLayoutDimension.absolute(each * 0.72 + (large ? 74 : 46))
                    let item = NSCollectionLayoutItem(layoutSize:.init(widthDimension:.fractionalWidth(1 / CGFloat(count)),heightDimension:.fractionalHeight(1)))
                    let part = NSCollectionLayoutSection(group:.horizontal(layoutSize:.init(widthDimension:.fractionalWidth(1),heightDimension:high),subitems:Array(repeating:item,count:count)))
                    part.contentInsets = .init(top:kit.gap,leading:kit.side,bottom:90,trailing:kit.side); part.interGroupSpacing = kit.gap; return part
                }
            }
            return UICollectionViewCompositionalLayout { _,_ in
                let size = NSCollectionLayoutSize(widthDimension:.fractionalWidth(1),heightDimension:.estimated(kit.hit + 6)), part = NSCollectionLayoutSection(group:.vertical(layoutSize:size,subitems:[NSCollectionLayoutItem(layoutSize:size)]))
                part.contentInsets = .init(top:6,leading:8,bottom:90,trailing:8); return part
            }
        }

        // MARK: What a hand does

        func collectionView(_ view:UICollectionView,didSelectItemAt path:IndexPath) {
            view.deselectItem(at:path,animated:false)
            guard let id = data.itemIdentifier(for:path), let item = items[id] else { return }
            if let tap { tap(item); return }
            let flags = list.panGestureRecognizer.modifierFlags
            if model.picking || flags.contains(.command) { TouchFeedback.shared.play(.traitTick); if model.chosen.remove(id) == nil { model.chosen.insert(id) }; return }
            if flags.contains(.shift), let first = ids.firstIndex(where:{ model.chosen.contains($0) }), let last = ids.firstIndex(of:id) { model.chosen = Set(ids[min(first,last)...max(first,last)]); return }
            if look == .gallery { if model.chosen == [id] { model.open(item) } else { model.chosen = [id]; TouchFeedback.shared.play(.traitTick) }; return }
            // A mouse chooses with one click and opens with two. A finger opens with one.
            if list.pointer { if let twice, twice.id == id, Date.now.timeIntervalSince(twice.time) < 0.45 { self.twice = nil; model.open(item) } else { twice = (id,.now); model.chosen = [id] } } else { model.chosen = [id]; model.open(item) }
        }
        func collectionView(_ view:UICollectionView,performPrimaryActionForItemAt path:IndexPath) {}
        func collectionView(_ view:UICollectionView,shouldBeginMultipleSelectionInteractionAt path:IndexPath) -> Bool { false }
        /// A frame pulled with the mouse from an empty place takes everything it touches.
        @objc private func pull(_ pan:UIPanGestureRecognizer) {
            let at = pan.location(in:list)
            switch pan.state {
            case .began:
                from = at; had = pan.modifierFlags.contains(.command) ? model.chosen : []
                let one = UIView(); one.backgroundColor = TideTheme.controlAccent.color.withAlphaComponent(0.13); one.layer.borderColor = TideTheme.controlAccent.color.withAlphaComponent(0.6).cgColor; one.layer.borderWidth = 1; one.layer.cornerRadius = 8; one.layer.cornerCurve = .continuous; list.addSubview(one); band = one
            case .changed:
                let frame = CGRect(x:min(from.x,at.x),y:min(from.y,at.y),width:abs(at.x - from.x),height:abs(at.y - from.y)); band?.frame = frame
                let inside = Set((list.collectionViewLayout.layoutAttributesForElements(in:frame) ?? []).filter { $0.frame.insetBy(dx:8,dy:8).intersects(frame) }.compactMap { data.itemIdentifier(for:$0.indexPath) }).union(had)
                if inside != model.chosen { model.chosen = inside; TouchFeedback.shared.play(.traitTick) }
            default: let gone = band; band = nil; UIView.animate(withDuration:0.15,animations:{ gone?.alpha = 0 }) { _ in gone?.removeFromSuperview() }
            }
        }
        func gestureRecognizerShouldBegin(_ one:UIGestureRecognizer) -> Bool { list.indexPathForItem(at:one.location(in:list)) == nil && look != .gallery && tap == nil }

        // MARK: Taken along

        func collectionView(_ view:UICollectionView,itemsForBeginning session:UIDragSession,at path:IndexPath) -> [UIDragItem] {
            guard let id = data.itemIdentifier(for:path), let item = items[id], item.path != nil, model.place != .trash else { return [] }
            let all = model.chosen.contains(id) ? model.picked : [item]
            session.localContext = GuestDrag(computer:model.session.id,paths:all.compactMap(\.path))
            return all.compactMap { one in
                guard let path = one.path else { return nil }
                let provider = NSItemProvider(); provider.suggestedName = one.name
                // Another app gets the file itself, and only once it is really dropped there.
                if one.kind == .file {
                    let type = UTType(filenameExtension:(one.name as NSString).pathExtension) ?? .data, link = model.session.link, name = one.name
                    provider.registerFileRepresentation(forTypeIdentifier:type.identifier,fileOptions:[],visibility:.all) { done in
                        let bar = Progress(totalUnitCount:100)
                        let work = Task { do {
                            let folder = FileManager.default.temporaryDirectory.appending(path:"drag-" + UUID().uuidString,directoryHint:.isDirectory); try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                            let copy = folder.appending(path:name); try await link.fetch(path,to:copy,most:.max) { bar.completedUnitCount = Int64($0 * 100); return !bar.isCancelled }; done(copy,false,nil)
                        } catch { done(nil,false,error) } }
                        bar.cancellationHandler = { work.cancel() }; return bar
                    }
                }
                let drag = UIDragItem(itemProvider:provider); drag.localObject = path; return drag
            }
        }
        private func goal(_ path:IndexPath?) -> String? { if let path, let id = data.itemIdentifier(for:path), let item = items[id], item.kind == .folder || item.kind == .volume { return item.path }; return model.folder }
        func collectionView(_ view:UICollectionView,canHandle session:UIDropSession) -> Bool { model.folder != nil }
        func collectionView(_ view:UICollectionView,dropSessionDidUpdate session:UIDropSession,withDestinationIndexPath path:IndexPath?) -> UICollectionViewDropProposal {
            guard goal(path) != nil else { return .init(operation:.forbidden) }
            let into = path.flatMap { data.itemIdentifier(for:$0) }.flatMap { items[$0] }.map { $0.kind == .folder } == true
            return .init(operation:(session.localDragSession?.localContext as? GuestDrag)?.computer == model.session.id ? .move : .copy,intent:into ? .insertIntoDestinationIndexPath : .unspecified)
        }
        func collectionView(_ view:UICollectionView,performDropWith coordinator:UICollectionViewDropCoordinator) {
            guard let folder = goal(coordinator.destinationIndexPath) else { return }
            if let drag = coordinator.session.localDragSession?.localContext as? GuestDrag, drag.computer == model.session.id { TouchFeedback.shared.play(.settle); model.drop(drag.paths,in:folder,copies:false); return }
            let model = model
            for one in coordinator.session.items {
                let type = one.itemProvider.registeredTypeIdentifiers.first ?? UTType.data.identifier
                one.itemProvider.loadFileRepresentation(forTypeIdentifier:type) { url,_ in
                    // The file is only there while this runs, so it is put somewhere else first.
                    guard let url else { return }
                    let keep = FileManager.default.temporaryDirectory.appending(path:"drop-" + UUID().uuidString,directoryHint:.isDirectory); try? FileManager.default.createDirectory(at:keep,withIntermediateDirectories:true)
                    let copy = keep.appending(path:url.lastPathComponent); guard (try? FileManager.default.copyItem(at:url,to:copy)) != nil else { return }
                    Task { @MainActor in TouchFeedback.shared.play(.settle); model.bring([copy],in:folder) }
                }
            }
        }
    }
}

/// How one file looks, whatever shape it has.
class FileFace:UICollectionViewCell,UITextFieldDelegate {
    let icon = UIImageView(), name = UILabel(), more = UILabel(), field = UITextField(), tick = UIImageView(), back = UIView()
    private(set) var item:GuestItem?; private var wait:Task<Void,Never>?; var side:CGFloat = 48, round:CGFloat = 16
    private weak var model:FilesModel?
    override init(frame:CGRect) {
        super.init(frame:frame)
        back.layer.cornerCurve = .continuous; back.isUserInteractionEnabled = false; icon.contentMode = .scaleAspectFit; icon.layer.cornerCurve = .continuous
        name.font = .face(forTextStyle:.footnote); name.textColor = TideTheme.ink.color; name.lineBreakMode = .byTruncatingMiddle; more.font = .face(forTextStyle:.caption1); more.textColor = TideTheme.secondary.color; for one in [name,more] { one.adjustsFontForContentSizeCategory = true }
        field.font = name.font; field.textColor = TideTheme.ink.color; field.isHidden = true; field.delegate = self; field.returnKeyType = .done; field.autocorrectionType = .no; field.autocapitalizationType = .none; field.backgroundColor = TideTheme.paper.color; field.layer.cornerRadius = 8; field.layer.cornerCurve = .continuous; field.layer.borderWidth = 2
        tick.contentMode = .center; for one in [back,icon,name,more,field,tick] as [UIView] { contentView.addSubview(one) }
        isAccessibilityElement = true
    }
    required init?(coder:NSCoder) { fatalError() }
    override func prepareForReuse() { super.prepareForReuse(); wait?.cancel(); item = nil; field.isHidden = true; name.isHidden = false; icon.image = nil }
    func show(_ next:GuestItem,on:Bool,picking:Bool,faint:Bool,kit:KitMeasure,model:FilesModel,writes:Bool) {
        let other = item?.id != next.id || item?.changed != next.changed || item?.size != next.size; item = next; self.model = model; measure(kit)
        name.text = next.name; more.text = detail(next)
        back.backgroundColor = TideTheme.controlAccent.color.withAlphaComponent(on ? 0.16 : 0); back.layer.cornerRadius = round
        alpha = faint ? 0.45 : next.readable ? 1 : 0.6
        tick.isHidden = !picking; if picking { tick.image = glyph(on ? "checkmark.circle.fill" : "circle",withConfiguration:UIImage.SymbolConfiguration(pointSize:20,weight:.medium)); tick.tintColor = on ? TideTheme.controlAccent.color : TideTheme.secondary.color }
        if !writes, !field.isHidden { field.isHidden = true; name.isHidden = false }
        if other || icon.image == nil {
            wait?.cancel(); picture(FileArt.image(next,side),false)
            if next.kind == .program { wait = Task { [weak self] in
                // The same picture as on the dock. A program that is not on it brings its own.
                for _ in 0..<20 {
                    if let session = model.state.session, let known = session.programs.first(where:{ $0.id == next.program }) { if let there = SeamIcon.image(known,session.id) { self?.picture(there,false); return } }
                    else if let name = next.icon, let there = NativeIcons.shared.image(name,model.state.link) { self?.picture(there,false); return }
                    try? await Task.sleep(for:.milliseconds(120)); if Task.isCancelled { return }
                }
            } }
            else if next.mime.hasPrefix("image/"), next.kind == .file { let pixels = Int(max(side,56) * max(2,traitCollection.displayScale)); wait = Task { [weak self] in if let data = await model.files.thumbnail(next,pixels:pixels), !Task.isCancelled, let image = await UIImage(data:data)?.byPreparingForDisplay(), self?.item?.id == next.id { self?.picture(image,true) } } }
        }
        accessibilityLabel = next.name; accessibilityValue = more.text; accessibilityTraits = on ? [.button,.selected] : .button; setNeedsLayout()
    }
    private func picture(_ image:UIImage,_ photo:Bool) { icon.image = image; icon.layer.cornerRadius = photo ? 7 : 0; icon.clipsToBounds = photo; setNeedsLayout() }
    /// The room a picture really takes, so that its round corners are its own.
    func fit(_ box:CGRect) -> CGRect { guard icon.clipsToBounds, let size = icon.image?.size, size.width > 0, size.height > 0 else { return box }; let scale = min(box.width / size.width,box.height / size.height); let to = CGSize(width:size.width * scale,height:size.height * scale); return CGRect(x:box.midX - to.width / 2,y:box.midY - to.height / 2,width:to.width,height:to.height) }
    func measure(_ kit:KitMeasure) {}
    func detail(_ item:GuestItem) -> String { "" }
    func write() {
        guard let item else { return }
        field.text = item.name; field.isHidden = false; name.isHidden = true; field.layer.borderColor = TideTheme.controlAccent.color.cgColor; field.becomeFirstResponder()
        // The ending stays what it is unless somebody wants to change it too.
        let stem = (item.name as NSString).deletingPathExtension; if let from = field.position(from:field.beginningOfDocument,offset:0), let to = field.position(from:from,offset:(item.kind == .folder ? item.name : stem).utf16.count) { field.selectedTextRange = field.textRange(from:from,to:to) }
    }
    func textFieldShouldReturn(_ field:UITextField) -> Bool { field.resignFirstResponder(); return true }
    func textFieldDidEndEditing(_ field:UITextField) { guard !field.isHidden else { return }; field.isHidden = true; name.isHidden = false; if let item { model?.rename(item,field.text ?? "") } }
    override var isHighlighted:Bool { didSet { UIView.animate(withDuration:isHighlighted ? 0.08 : 0.28,delay:0,usingSpringWithDamping:0.8,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState]) { self.icon.transform = self.isHighlighted ? CGAffineTransform(scaleX:0.93,y:0.93) : .identity } } }
}
final class FileTile:FileFace {
    override init(frame:CGRect) { super.init(frame:frame); name.textAlignment = .center; name.numberOfLines = 2; more.isHidden = true; field.textAlignment = .center }
    required init?(coder:NSCoder) { fatalError() }
    override func measure(_ kit:KitMeasure) { side = kit.tile * 0.62 }
    override func layoutSubviews() {
        super.layoutSubviews(); let wide = contentView.bounds.width, side = min(side,contentView.bounds.height - 44)
        back.frame = contentView.bounds.insetBy(dx:3,dy:0); icon.bounds.size = fit(CGRect(x:0,y:0,width:side,height:side)).size; icon.center = CGPoint(x:wide / 2,y:8 + side / 2)
        let size = name.sizeThatFits(CGSize(width:wide - 14,height:60)); name.frame = CGRect(x:7,y:side + 13,width:wide - 14,height:min(size.height,contentView.bounds.height - side - 14)); field.frame = CGRect(x:4,y:side + 10,width:wide - 8,height:30); tick.frame = CGRect(x:wide - 32,y:4,width:26,height:26)
    }
}
final class FileLine:FileFace {
    private let date = UILabel(), arrow = UIImageView()
    private var kit = KitMeasure()
    override init(frame:CGRect) { super.init(frame:frame); name.font = .face(forTextStyle:.body); field.font = name.font; date.font = more.font; date.textColor = more.textColor; date.adjustsFontForContentSizeCategory = true; arrow.contentMode = .center; arrow.tintColor = TideTheme.secondary.color; contentView.addSubview(date); contentView.addSubview(arrow); round = 12 }
    required init?(coder:NSCoder) { fatalError() }
    override func measure(_ kit:KitMeasure) { self.kit = kit; side = kit.icon + 12; arrow.image = item?.kind == .folder ? glyph(effectiveUserInterfaceLayoutDirection == .rightToLeft ? "chevron.left" : "chevron.right",withConfiguration:UIImage.SymbolConfiguration(pointSize:11,weight:.medium)) : nil }
    override func detail(_ item:GuestItem) -> String {
        date.text = item.trash?.deleted.map { $0.formatted(date:.abbreviated,time:.shortened) } ?? (item.changed > .distantPast ? item.changed.formatted(date:.abbreviated,time:.shortened) : "")
        if let from = item.trash?.original { return (from as NSString).deletingLastPathComponent }
        if let used = item.used, let total = item.total, total > 0 { return FileTools.size(used) + " / " + FileTools.size(total) }
        return item.summary ?? (item.kind == .file ? FileTools.size(item.size) : "")
    }
    override func layoutSubviews() {
        super.layoutSubviews(); let box = contentView.bounds, right = effectiveUserInterfaceLayoutDirection == .rightToLeft, wide = box.width > 560
        func put(_ view:UIView,_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat) { view.frame = CGRect(x:right ? box.width - x - w : x,y:y,width:max(0,w),height:h) }
        back.frame = box.insetBy(dx:0,dy:1); let start:CGFloat = tick.isHidden ? 10 : 40; if !tick.isHidden { put(tick,8,0,28,box.height) }
        icon.frame = fit(CGRect(x:right ? box.width - start - side : start,y:(box.height - side) / 2,width:side,height:side)); let x = start + side + 12, end:CGFloat = arrow.image == nil ? 12 : 32
        put(arrow,box.width - 28,0,20,box.height); date.isHidden = box.width < 380; for one in [name,more,date] { one.textAlignment = right ? .right : .left }
        if wide { put(name,x,0,box.width - x - 330 - end,box.height); put(more,box.width - end - 320,0,120,box.height); put(date,box.width - end - 190,0,190,box.height) }
        else {
            let has = !(more.text ?? "").isEmpty || !date.isHidden && !(date.text ?? "").isEmpty, mid = box.height / 2
            put(name,x,has ? mid - 21 : 0,box.width - x - end,has ? 23 : box.height); let small = min(150,more.sizeThatFits(box.size).width); put(more,x,mid + 3,date.isHidden ? box.width - x - end : small,17); put(date,x + small + (small > 0 ? 12 : 0),mid + 3,box.width - x - small - end - 12,17)
        }
        field.frame = name.frame.insetBy(dx:-6,dy:wide ? 6 : -4)
    }
    override func preferredLayoutAttributesFitting(_ attributes:UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes { let size = attributes.copy() as! UICollectionViewLayoutAttributes; size.frame.size.height = max(kit.hit + 6,name.font.lineHeight + (attributes.frame.width > 560 ? 16 : more.font.lineHeight + 16)); return size }
}

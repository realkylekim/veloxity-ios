import SwiftUI
import UIKit
import Photos
import UniformTypeIdentifiers


private final class DepthPreview: UIImageView {
    var activate: (() -> Void)?
    override func accessibilityActivate() -> Bool {
        activate?()
        return true
    }
}

private final class DepthGlass: UIVisualEffectView {
    private let primary: Bool
    private let selection = UIView()

    init(radius: CGFloat, primary: Bool = false) {
        self.primary = primary
        super.init(effect: nil)
        if #available(iOS 26, *) {
            cornerConfiguration = radius == 29 ? .uniformCorners(radius:29) : .capsule()
        } else {
            layer.cornerRadius = radius
            layer.cornerCurve = .continuous
            clipsToBounds = true
        }
        selection.isUserInteractionEnabled = false
        selection.clipsToBounds = true
        if #available(iOS 26,*) { selection.cornerConfiguration = .capsule() }
        selection.backgroundColor = UIColor(white:0.95,alpha:1)
        contentView.addSubview(selection)
        updateMaterial()
    }

    required init?(coder: NSCoder) { fatalError() }

    func updateMaterial() {
        if #available(iOS 26,*), !UIAccessibility.isReduceTransparencyEnabled {
            let glass = UIGlassEffect(style:.regular)
            glass.isInteractive = primary
            if primary { glass.tintColor = UIColor(white:1,alpha:0.96) }
            backgroundColor = .clear
            layer.borderWidth = 0
            effect = glass
        } else {
            effect = nil
            backgroundColor = primary ? .white : UIColor(white:0.18,alpha:1)
            layer.borderColor = UIColor.white.withAlphaComponent(0.15).cgColor
            layer.borderWidth = 0.5
        }
    }

    func stopSelectionAnimation() {
        selection.layer.removeAllAnimations()
    }

    // A single solid selection travels within the native glass, never a second glass pane.
    func select(_ target: CGRect, animated: Bool) {
        guard !target.isEmpty, target != selection.frame else { return }
        let move = {
            self.selection.frame = target
            self.selection.layer.cornerRadius = min(target.width,target.height)/2
        }
        if animated && !selection.frame.isEmpty && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration:0.28,delay:0,usingSpringWithDamping:0.88,initialSpringVelocity:0,
                           options:[.beginFromCurrentState,.allowUserInteraction],animations:move)
        } else { move() }
    }
}

private final class DepthChip: UIButton {
    var gradient: CAGradientLayer?
    var swatchTitle: UILabel?
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let gradient else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        swatchTitle?.frame = CGRect(x:0,y:bounds.height-13,width:bounds.width,height:14)
        gradient.frame = CGRect(x:4,y:3,width:bounds.width-8,height:max(10,bounds.height-24))
        gradient.cornerRadius = gradient.frame.height/2
        if let ring = layer.sublayers?.first(where: { $0.name == "ring" }) {
            ring.frame = gradient.frame.insetBy(dx: -3,dy: -3)
            ring.cornerRadius = ring.frame.height/2
        }
        CATransaction.commit()
    }
    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.56 : 1 }
    }
}

/// Coordinates are in the editor's window, including asymmetric safe areas.
/// The three columns depend on the available width, never on the current
/// label or value. Compact panes and large type put the track on a second line.
final class DepthAdjustmentRow: UIView {
    let title = UILabel()
    let slider = UISlider()
    let value = UILabel()

    static func minimumHeight(width:CGFloat, category:UIContentSizeCategory) -> CGFloat {
        let needsTwoLines = width < 292 || category.isAccessibilityCategory
            || (category >= .extraExtraLarge && width < 380)
        return needsTwoLines ? 80 : 46
    }

    init(name:String) {
        super.init(frame:.zero)
        title.text = name
        title.font = UIFontMetrics(forTextStyle:.subheadline).scaledFont(for:.face(ofSize:14,weight:.medium),maximumPointSize:21)
        title.textColor = UIColor(white:0.93,alpha:1)
        value.font = UIFontMetrics(forTextStyle:.footnote).scaledFont(for:.digits(ofSize:13,weight:.semibold),maximumPointSize:20)
        value.textColor = .white
        for label in [title,value] {
            label.adjustsFontForContentSizeCategory = true
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.79
            label.isAccessibilityElement = false
            addSubview(label)
        }
        slider.accessibilityLabel = name
        slider.minimumTrackTintColor = .white
        slider.maximumTrackTintColor = .white.withAlphaComponent(0.23)
        addSubview(slider)
    }
    required init?(coder:NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let area = bounds.insetBy(dx:6,dy:0)
        let stacked = Self.minimumHeight(width:bounds.width,category:traitCollection.preferredContentSizeCategory) > 46
        let digits = stacked ? min(80,area.width * 0.34) : 50
        let names = stacked ? area.width-digits-8 : min(104,area.width*0.31)
        let height = stacked ? area.height-44 : area.height
        value.textAlignment = rtl ? .left : .right
        title.frame = CGRect(x:rtl ? area.maxX-names : area.minX,y:0,width:names,height:height)
        value.frame = CGRect(x:rtl ? area.minX : area.maxX-digits,y:0,width:digits,height:height)
        let left = area.minX + (rtl ? digits : names) + 8
        slider.frame = stacked
            ? CGRect(x:area.minX,y:height,width:area.width,height:44)
            : CGRect(x:left,y:0,width:max(0,area.width-names-digits-16),height:area.height)
    }
}

/// A split keeps image controls with the canvas and adjustments on the other side.
struct DepthLayout {
    let header, stage, modes, panel, tools: CGRect
    let modeRow: CGRect

    /// The panel is a capacity, not a fixed height. Centre it next to the
    /// photo in a spread, or anchor its lower edge just above the tool strip.
    func inspector(rows:Int, minimumRowHeight:CGFloat = 46) -> CGRect {
        let rowHeight:CGFloat = max(minimumRowHeight,panel.width >= 400 ? 56 : 50)
        let height = min(panel.height,16 + CGFloat(max(1,rows)) * rowHeight)
        let beside = panel.minX >= stage.maxX
        let y = panel.minY + (panel.height-height) * (beside ? 0.5 : 1)
        return CGRect(x:panel.minX,y:y,width:panel.width,height:height)
    }

    init(safe: CGRect, division: CGRect?) {
        let wide = safe.width >= 600
        let spacious = wide && safe.height >= 480
        let edge = wide ? min(52,max(24,safe.width * 0.04)) : min(20,max(12,safe.width * 0.04))
        let top: CGFloat = spacious ? min(32,max(20,safe.height * 0.038)) : 6
        let bottom: CGFloat = spacious ? min(40,max(24,safe.height * 0.04)) : 6
        let gap: CGFloat = spacious ? 20 : safe.height < 650 ? 8 : 16
        let band: CGFloat = spacious ? 68 : safe.height < 650 ? 54 : 62
        let usable = safe.insetBy(dx:edge,dy:0)
        header = CGRect(x:usable.minX,y:safe.minY+top,width:usable.width,height:44)
        let start = header.maxY + gap
        let end = safe.maxY - bottom
        let height = max(1,end-start)
        let seam = division?.intersection(usable)
        let book = seam.flatMap { $0.height > $0.width && !$0.isEmpty ? $0 : nil }
        let desk = seam.flatMap { $0.width > $0.height && !$0.isEmpty ? $0 : nil }
        let split = desk == nil && (book != nil || safe.width > safe.height) && usable.width >= 548
        let target = min(282,max(200,safe.height * 0.34))
        let modeHeight: CGFloat = 54
        let row: CGRect
        if split {
            let gutter = max(20,edge)
            let inspector = min(464,max(284,usable.width * 0.435))
            let right = book.map { $0.maxX + gutter/2 } ?? (usable.maxX-inspector)
            let left = book.map { $0.minX - gutter/2 } ?? (right-gutter)
            let width = min(500,max(1,usable.maxX-right))
            let x = right + (usable.maxX-right-width)/2
            let canvas = max(1,left-usable.minX)
            // Give a landscape photograph and its controls the same baseline.
            // Taller views can still make use of the extra space on the canvas.
            let stageH = max(1,min(height-band-gap,max(target,canvas*2/3)))
            let panelH = min(304,stageH)
            let middle = start + (height-stageH-gap-band)/2
            stage = CGRect(x:usable.minX,y:middle,width:canvas,height:stageH)
            let inset = (stageH-panelH)/2
            panel = CGRect(x:x,y:middle+inset,width:width,height:panelH)
            tools = CGRect(x:x,y:panel.maxY+gap,width:width,height:band)
            row = CGRect(x:stage.midX-min(canvas,520)/2,y:stage.maxY+gap+(band-modeHeight)/2,
                         width:min(canvas,520),height:modeHeight)
        } else {
            let width = min(usable.width,wide ? 680 : 520)
            let x = safe.midX-width/2
            tools = CGRect(x:x,y:end-band,width:width,height:band)
            let panelTop = desk.map { $0.maxY + gap } ?? (start + modeHeight + gap*2 + min(150,height*0.28))
            let panelH = max(1,min(wide ? target : min(target,224),tools.minY-gap-panelTop))
            panel = CGRect(x:x,y:tools.minY-gap-panelH,width:width,height:panelH)
            let rowBottom = min(panel.minY,desk?.minY ?? panel.minY)-gap
            row = CGRect(x:x,y:rowBottom-modeHeight,width:width,height:modeHeight)
            stage = CGRect(x:usable.minX,y:start,width:usable.width,height:max(1,row.minY-gap-start))
        }
        modeRow = row
        let modeWidth = min(188,max(144,row.width*0.43))
        modes = CGRect(x:row.midX+28-modeWidth/2,y:row.minY,width:modeWidth,height:modeHeight)
    }
}

private final class DepthSelection: ObservableObject {
    @Published var index = 0
    let canvas = UIView()
    var inRail = false
}

/// Keep a single live backdrop for the photo. TabView otherwise supplies
/// its own opaque system background when it hosts a transparent page.
private struct DepthTabCanvas: UIViewRepresentable {
    @ObservedObject var selection:DepthSelection
    let index:Int
    func makeUIView(context:Context) -> UIView { UIView() }
    func updateUIView(_ host:UIView,context:Context) {
        guard selection.inRail, selection.index == index, selection.canvas.superview !== host else { return }
        host.addSubview(selection.canvas)
        selection.canvas.frame = host.bounds
        selection.canvas.autoresizingMask = [.flexibleWidth,.flexibleHeight]
    }
}

private struct DepthToolTabs: View {
    @ObservedObject var selection:DepthSelection
    let choose:(Int) -> Void

    var body: some View {
        TabView(selection:Binding(get:{ selection.index },set:choose)) {
            ForEach(DepthTool.allCases) { tool in
                Tab(value:tool.rawValue) {
                    DepthTabCanvas(selection:selection,index:tool.rawValue)
                        .toolbarVisibility(.visible,for:.tabBar)
                        .ignoresSafeArea(.container)
                } label:{
                    Image(icon:tool.symbol)
                        .accessibilityLabel(Text(tool.name))
                        .accessibilityIdentifier("depth."+tool.id)
                }
            }
        }
        .tabViewStyle(.tabBarOnly)
        .tint(.white)
    }
}

private enum DepthTool:Int,CaseIterable,Identifiable {
    case color, tone, gradient, wave, dots, crop
    var id:String { String(describing:self) }
    var name:String {
        [L10n.string("vault.depth_editor.color", table: .vault),L10n.string("vault.depth_editor.tone", table: .vault),L10n.string("vault.depth.gradient", table: .vault),
         L10n.string("vault.depth_editor.wave", table: .vault),L10n.string("vault.depth_editor.dots", table: .vault),L10n.string("vault.depth_editor.crop", table: .vault)][rawValue]
    }
    var symbol:String {
        ["circle.lefthalf.filled","sun.max","sparkles","water.waves","circle.hexagongrid.fill","crop"][rawValue]
    }
}

final class DepthEditorController: UIViewController, UIColorPickerViewControllerDelegate {
    var onSave: ((String) -> Void)?
    private var png = true
    private let saveGroup = DepthGlass(radius:22,primary:true)
    private let separator = UIView()
    private lazy var format = button("format","chevron.down",L10n.string("vault.depth_editor.save_format", table: .vault)) { _ in }
    private let original: UIImage
    private let preview = DepthPreview()
    private let background = UIImageView()
    private let shade = CAGradientLayer()
    private let backdrop = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
    private let header = UIVisualEffectView(effect:nil), modes = DepthGlass(radius: 24)
    private let tools = DepthGlass(radius: 32), panel = DepthGlass(radius: 29)
    private let controlScroll = UIScrollView()
    private let controls = UIStackView(), notice = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let worker = DispatchQueue(label: "si.veloxity.depth",qos: .userInitiated)
    private var engine: DepthRenderer?
    private var edit = DepthEdit()
    private var history: [DepthEdit] = [], redo: [DepthEdit] = []
    private var rendered: UIImage?
    private var busy = false, dirty = false, saving = false, enlarged = false, comparing = false
    private var activeTool = 0
    private var trackingTool: Int?
    private let toolFeedback = UISelectionFeedbackGenerator()
    private var toolTabs: UIHostingController<DepthToolTabs>?
    private let selection = DepthSelection()
    private struct InspectorKey: Equatable {
        let tool, mode: Int
    }
    private var lastInspector: InspectorKey?
    private var modeButtons: [UIButton] = [], toolButtons: [UIButton] = []
    private var hideNotice: DispatchWorkItem?
    private var orbit: Timer?
    private var reveal: (from: DepthEdit, start: CFTimeInterval)?
    private var dragStart = DepthEdit()
    private var selectedRatio: Float { edit.cropRatio > 0 ? edit.cropRatio : Float(original.size.width / max(original.size.height,1)) }

    private lazy var back = button("back", "chevron.left", L10n.string("vault.depth_album.back", table: .vault)) { $0.dismiss(animated: true) }
    private lazy var undo = button("undo","arrow.uturn.backward",L10n.string("vault.depth_editor.undo", table: .vault)) { $0.restore(false) }
    private lazy var share = button("share","square.and.arrow.up",L10n.string("vault.depth_album.share", table: .vault)) { $0.export(true) }
    private lazy var save = button("save",nil,L10n.string("vault.depth_editor.save", table: .vault)) { $0.export(false) }
    private lazy var options = button("options","ellipsis",L10n.string("vault.library.more", table: .vault)) { _ in }
    private lazy var compare = button("original","photo.on.rectangle.angled",L10n.string("vault.depth_editor.original", table: .vault)) { editor in
        editor.comparing.toggle()
        editor.updatePreview()
    }
    private lazy var retry = button("retry","arrow.clockwise",L10n.string("vault.library.retry", table: .vault)) { $0.prepare() }

    init(image: UIImage) {
        original = image
        super.init(nibName: nil,bundle: nil)
        modalPresentationStyle = .fullScreen
        overrideUserInterfaceStyle = .dark
    }
    required init?(coder: NSCoder) { fatalError() }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var prefersStatusBarHidden: Bool { enlarged }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stopSpin()
    }

    private func button(_ id: String, _ icon: String?, _ title: String, _ action: @escaping (DepthEditorController) -> Void) -> UIButton {
        let b = DepthChip()
        b.accessibilityIdentifier = "depth."+id
        b.accessibilityLabel = title
        b.tintColor = .white
        b.backgroundColor = UIColor(white: 1,alpha: 0.14)
        b.layer.cornerRadius = 22
        b.layer.borderColor = UIColor.white.withAlphaComponent(0.15).cgColor
        b.layer.borderWidth = 0.5
        if let icon { b.setImage(UIImage(icon: icon,withConfiguration: UIImage.SymbolConfiguration(pointSize: 17,weight: .medium)),for: .normal) }
        b.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            action(self)
        },for: .touchUpInside)
        return b
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        background.contentMode = .scaleAspectFill
        background.image = original
        background.alpha = 0.76
        [background,backdrop].forEach(selection.canvas.addSubview)
        [selection.canvas,preview,header,compare,modes,panel,tools,spinner,notice,retry].forEach(view.addSubview)
        shade.colors = [0.44,0.52,0.82,0.48,0.05].map { UIColor.black.withAlphaComponent($0).cgColor }
        shade.locations = [0,0.30,0.55,0.73,1]
        backdrop.contentView.layer.addSublayer(shade)
        [share,saveGroup,options].forEach(header.contentView.addSubview)
        [back,undo].forEach(view.addSubview)
        [save,format,separator].forEach(saveGroup.contentView.addSubview)
        NotificationCenter.default.addObserver(self,selector:#selector(updateMaterials),
            name:UIAccessibility.reduceTransparencyStatusDidChangeNotification,object:nil)
        updateMaterials()
        separator.backgroundColor = UIColor.black.withAlphaComponent(0.2)
        for b in [save,format] {
            b.layer.borderWidth = 0
            b.backgroundColor = .clear
            b.tintColor = .black
        }
        format.showsMenuAsPrimaryAction = true
        format.setPreferredSymbolConfiguration(.init(pointSize:14,weight:.semibold),forImageIn:.normal)

        save.setTitle(L10n.string("vault.depth_editor.save", table: .vault),for: .normal)
        save.setTitleColor(.black,for: .normal)
        save.titleLabel?.font = .face(ofSize: 15,weight: .semibold)

        options.showsMenuAsPrimaryAction = true
        undo.menu = UIMenu(children: [UIAction(title: L10n.string("vault.depth_editor.redo", table: .vault),image: UIImage(icon: "arrow.uturn.forward")) { [weak self] _ in self?.restore(true) }])
        notice.backgroundColor = UIColor.black.withAlphaComponent(0.84)
        notice.textAlignment = .center
        notice.font = .face(ofSize: 14,weight: .medium)
        notice.layer.cornerRadius = 20
        notice.clipsToBounds = true
        notice.numberOfLines = 2
        spinner.hidesWhenStopped = true
        preview.activate = { [weak self] in self?.enlarge() }
        preview.isUserInteractionEnabled = true
        preview.contentMode = .scaleAspectFit
        preview.clipsToBounds = true
        preview.layer.cornerRadius = 11
        preview.isAccessibilityElement = true
        preview.accessibilityLabel = L10n.string("accessibility.depth_editor.depth_preview", table: .accessibility)
        preview.accessibilityIdentifier = "depth.preview"
        preview.accessibilityTraits = [.image,.button]
        preview.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: L10n.string("vault.depth_editor.rotate_left", table: .vault)) { [weak self] _ in self?.rotate(-0.3); return true },
            UIAccessibilityCustomAction(name: L10n.string("vault.depth_editor.rotate_right", table: .vault)) { [weak self] _ in self?.rotate(0.3); return true }
        ]
        preview.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(enlarge)))
        preview.addGestureRecognizer(UILongPressGestureRecognizer(target:self,action:#selector(hold(_:))))
        preview.addGestureRecognizer(UIPanGestureRecognizer(target:self,action:#selector(pan(_:))))
        preview.addGestureRecognizer(UIPinchGestureRecognizer(target:self,action:#selector(pinch(_:))))
        controls.axis = .vertical
        controls.distribution = .fillEqually
        controlScroll.contentInsetAdjustmentBehavior = .never
        controlScroll.showsVerticalScrollIndicator = true
        controlScroll.isDirectionalLockEnabled = true
        panel.accessibilityIdentifier = "depth.inspector"
        panel.contentView.addSubview(controlScroll)
        controlScroll.addSubview(controls)
        modes.addInteraction(UILargeContentViewerInteraction())
        let modeNames = [L10n.string("vault.depth_editor.flat", table: .vault),L10n.string("vault.depth.layers", table: .vault),"3D"]
        for (index,name) in modeNames.enumerated() {
            let b = segment(["flat","layers","3d"][index],["rectangle","square.3.layers.3d","cube"][index],name,iconOnly:true) { $0.changeMode(index) }
            modeButtons.append(b)
            modes.contentView.addSubview(b)
        }
        let scrub = UIPanGestureRecognizer(target: self, action: #selector(scrubTools(_:)))
        scrub.maximumNumberOfTouches = 1
        tools.addGestureRecognizer(scrub)
        for tool in DepthTool.allCases {
            let b = segment(tool.id,tool.symbol,tool.name,iconOnly:true) { $0.chooseTool(tool.rawValue) }
            toolButtons.append(b)
            tools.contentView.addSubview(b)
        }
        refresh()
        prepare()
    }

    // Preview the tool under the finger, but rebuild the inspector only on release.
    @objc private func scrubTools(_ gesture: UIPanGestureRecognizer) {
        guard let first = toolButtons.first, let last = toolButtons.last,
              first.bounds.width > 0 else { return }
        let x = min(last.center.x, max(first.center.x, gesture.location(in: tools.contentView).x))
        let index = min(toolButtons.count - 1, Int(((x - first.center.x) / first.bounds.width).rounded()))
        switch gesture.state {
        case .began, .changed:
            if trackingTool == nil {
                tools.stopSelectionAnimation()
                toolFeedback.prepare()
            }
            if trackingTool != index {
                if (trackingTool ?? activeTool) != index { toolFeedback.selectionChanged() }
                trackingTool = index
                highlightTools(index)
            }
            var frame = toolButtons[index].frame
            if !UIAccessibility.isReduceMotionEnabled { frame.origin.x = x - frame.width / 2 }
            tools.select(frame, animated: false)
        case .ended, .cancelled, .failed:
            trackingTool = nil
            let target = gesture.state == .ended ? index : activeTool
            if target == activeTool {
                highlightTools(activeTool)
                tools.select(toolButtons[activeTool].frame, animated: true)
            } else {
                chooseTool(target)
            }
        default: break
        }
    }

    private func highlightTools(_ selected: Int) {
        for (index, button) in toolButtons.enumerated() {
            button.accessibilityTraits = index == selected ? [.button, .selected] : .button
            button.setNeedsUpdateConfiguration()
        }
    }

    private func chooseTool(_ index:Int) {
        guard index != activeTool, toolButtons.indices.contains(index) else { return }
        activeTool = index
        selection.index = index
        refresh()
    }

    // UIKit chooses the trailing icon rail in an open Duo window. A single
    // canvas and glass inspector persist across native tab transitions.
    private func updateToolTabs(visible:Bool) {
        tools.isHidden = visible
        selection.inRail = visible
        guard visible else {
            if let tabs = toolTabs {
                tabs.willMove(toParent:nil)
                tabs.view.removeFromSuperview()
                tabs.removeFromParent()
                toolTabs = nil
                view.insertSubview(selection.canvas,at:0)
            }
            selection.canvas.frame = view.bounds
            return
        }
        if toolTabs == nil {
            let tabs = UIHostingController(rootView:DepthToolTabs(selection:selection) { [weak self] index in
                self?.chooseTool(index)
            })
            addChild(tabs)
            tabs.view.backgroundColor = .clear
            tabs.view.tintColor = .white
            view.insertSubview(tabs.view,belowSubview:preview)
            tabs.didMove(toParent:self)
            toolTabs = tabs
        }
        guard let tabs = toolTabs else { return }
        tabs.view.frame = view.bounds
        tabs.view.alpha = tools.alpha
        tabs.view.isUserInteractionEnabled = tools.isUserInteractionEnabled
    }

    @objc private func updateMaterials() {
        let opaque = UIAccessibility.isReduceTransparencyEnabled
        background.isHidden = opaque
        backdrop.isHidden = opaque
        [saveGroup,modes,panel,tools].forEach { $0.updateMaterial() }
        if #available(iOS 26,*), !opaque {
            let container = UIGlassContainerEffect()
            container.spacing = 5
            header.effect = container
        } else { header.effect = nil }
        for (button,symbol) in [(back,"chevron.left"),(undo,"arrow.uturn.backward"),(share,"square.and.arrow.up"),
                                (options,"ellipsis"),(compare,"photo.on.rectangle.angled"),(retry,"arrow.clockwise")] {
            let image = UIImage(icon:symbol,withConfiguration:UIImage.SymbolConfiguration(pointSize:17,weight:.medium))
            if #available(iOS 26,*), !opaque {
                var config = UIButton.Configuration.glass()
                config.cornerStyle = .capsule
                config.image = image
                config.contentInsets = .zero
                config.baseForegroundColor = .white
                button.backgroundColor = .clear
                button.layer.borderWidth = 0
                button.configuration = config
            } else {
                button.configuration = nil
                button.setImage(image,for:.normal)
                button.backgroundColor = UIColor(white:0.18,alpha:1)
                button.layer.borderWidth = 0.5
            }
        }
        updateComparison()
    }

    private func updateComparison() {
        if #available(iOS 26,*), !UIAccessibility.isReduceTransparencyEnabled {
            guard compare.isSelected != comparing else { return }
            compare.isSelected = comparing
            compare.configuration?.baseForegroundColor = comparing ? .black : .white
            compare.configuration?.baseBackgroundColor = comparing ? .white : nil
        } else {
            compare.tintColor = comparing ? .black : .white
            compare.backgroundColor = comparing ? .white : UIColor(white:0.18,alpha:1)
        }
    }

    private func segment(_ id: String,_ icon: String,_ name: String,iconOnly: Bool = false,_ action: @escaping (DepthEditorController)->Void) -> UIButton {
        let b = button(id,nil,name,action)
        var config = UIButton.Configuration.plain()
        config.image = UIImage(icon: icon,withConfiguration: UIImage.SymbolConfiguration(pointSize: iconOnly ? 19 : 16,weight: .medium))
        config.imagePlacement = iconOnly ? .leading : .top
        config.imagePadding = iconOnly ? 0 : 2
        config.contentInsets = .zero
        config.title = iconOnly ? nil : name
        if iconOnly { b.largeContentImage = config.image; b.largeContentTitle = name; b.showsLargeContentViewer = true }
        config.titleLineBreakMode = .byClipping
        config.titleTextAttributesTransformer = .init { original in
            var attr = original
            attr.font = .face(ofSize: 11,weight: .medium)
            return attr
        }
        config.background = .clear()
        b.configuration = config
        b.configurationUpdateHandler = { button in
            let ink: UIColor = button.accessibilityTraits.contains(.selected) ? .black : .white.withAlphaComponent(0.82)
            button.tintColor = ink
            button.configuration?.baseForegroundColor = ink
            button.configuration?.imageColorTransformer = UIConfigurationColorTransformer { _ in ink }
            button.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
                var result = attrs
                result.foregroundColor = ink
                result.font = .face(ofSize:11,weight:.medium)
                return result
            }
        }
        b.backgroundColor = .clear
        b.layer.borderWidth = 0
        b.clipsToBounds = true
        if #available(iOS 26,*) { b.cornerConfiguration = .capsule() }
        return b
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.bounds.inset(by:view.safeAreaInsets)
        background.frame = view.bounds
        backdrop.frame = view.bounds
        shade.frame = view.bounds
        guard !safe.isEmpty else { return }
        var division: CGRect?
        if #available(iOS 27.1,*) {
            division = view.reservedRegions(kind:.division).first { $0.frame.intersects(safe) }?.frame
        }
        let layout = DepthLayout(safe:safe,division:division)
        header.frame = layout.header
        let headerWidth = header.bounds.width
        let gap = min(12,max(2,(headerWidth-266)/4))
        let rail = DuoActionRail.media(in:view)
        updateToolTabs(visible:rail?.toolFrame(count:toolButtons.count) != nil)
        back.frame = rail?.buttonFrame(0) ?? CGRect(origin:header.frame.origin,size:CGSize(width:44,height:44))
        undo.frame = rail?.buttonFrame(1) ?? back.frame.offsetBy(dx:44+gap,dy:0)
        for (b,x) in [(share,headerWidth-178-2*gap),(saveGroup,headerWidth-134-gap),(options,headerWidth-44)] {
            b.frame = CGRect(x:x,y:0,width:b == saveGroup ? 90 : 44,height:44)
        }
        save.frame = CGRect(x:3,y:0,width:48,height:44)
        format.frame = CGRect(x:51,y:0,width:38,height:44)
        separator.frame = CGRect(x:51,y:13,width:0.5,height:18)
        tools.frame = layout.tools
        if #unavailable(iOS 26) { tools.layer.cornerRadius = tools.bounds.height/2 }
        let pad: CGFloat = layout.panel.width >= 400 ? 18 : 12
        let rowHeight = DepthAdjustmentRow.minimumHeight(width:layout.panel.width-2*pad,category:traitCollection.preferredContentSizeCategory)
        panel.frame = layout.inspector(rows:controls.arrangedSubviews.count, minimumRowHeight:rowHeight)
        controlScroll.frame = panel.bounds.insetBy(dx:pad,dy:min(8,panel.bounds.height/4))
        let contentSize = CGSize(width:controlScroll.bounds.width,height:max(controlScroll.bounds.height,CGFloat(controls.arrangedSubviews.count)*rowHeight))
        // Lay the incoming stack out at its final size before fading it in.
        // Otherwise UIKit animates new sliders from zero in the upper left.
        UIView.performWithoutAnimation {
            controls.frame = CGRect(origin:.zero,size:contentSize)
            controls.layoutIfNeeded()
        }
        if controlScroll.contentSize != contentSize { controlScroll.contentSize = contentSize }
        modes.frame = layout.modes
        let row = layout.modeRow
        compare.frame = CGRect(x:modes.frame.minX-56,y:row.midY-22,width:44,height:44)
        for (list,bar) in [(modeButtons,modes),(toolButtons,tools)] {
            let itemW = (bar.bounds.width-8)/CGFloat(list.count)
            let itemH = bar.bounds.height-8
            for (idx,b) in list.enumerated() {
                b.frame = CGRect(x:4+CGFloat(idx)*itemW,y:4,width:itemW,height:itemH)
                b.layer.cornerRadius = min(itemW,b.bounds.height)/2
                if b.accessibilityTraits.contains(.selected), bar !== tools || trackingTool == nil { bar.select(b.frame,animated:false) }
            }
        }
        let stage = enlarged ? view.bounds : layout.stage
        let ratio = comparing ? original.size.width/max(1,original.size.height) : CGFloat(selectedRatio)
        let w = min(stage.width,stage.height*ratio)
        let h = w/max(ratio,0.0001)
        preview.frame = CGRect(x:stage.midX-w/2,y:stage.midY-h/2,width:w,height:h)
        let noticeWidth = min(300,stage.width)
        notice.frame = CGRect(x:stage.midX-noticeWidth/2,y:stage.midY-20,width:noticeWidth,height:40)
        spinner.center = CGPoint(x:stage.midX,y:stage.midY-40)
        retry.frame = CGRect(x:stage.midX-22,y:stage.midY+26,width:44,height:44)
    }

    private func prepare() {
        retry.isHidden = true
        preview.image = original
        preview.alpha = 0.45
        feedback(L10n.string("vault.depth_editor.estimating_depth", table: .vault),persistent:true)
        spinner.startAnimating()
        Task { [weak self] in
            do { try await ModelStore.shared.install([.depth]) }
            catch { self?.failed(); return }
            self?.estimate()
        }
    }

    private func estimate() {
        let image = original
        worker.async { [weak self] in
            do {
                let factor = min(image.scale,4096 / max(1,image.size.width,image.size.height))
                let format = UIGraphicsImageRendererFormat()
                format.scale = factor
                format.opaque = true
                format.preferredRange = .standard
                let normalized = UIGraphicsImageRenderer(size:image.size,format:format).image { _ in
                    image.draw(in:CGRect(origin:.zero,size:image.size))
                }
                guard let cg = normalized.cgImage else { throw DepthRenderer.Failure.photo }
                let engine = try DepthRenderer(cg)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.engine = engine
                    self.render()
                }
            } catch {
                DispatchQueue.main.async { self?.failed() }
            }
        }
    }

    private func failed() {
        stopSpin()
        engine = nil
        spinner.stopAnimating()
        feedback(L10n.string("vault.depth_editor.couldn_t_render_depth_try", table: .vault),persistent:true)
        retry.isHidden = false
        refresh()
    }

    private func feedback(_ message: String,persistent: Bool = false) {
        hideNotice?.cancel()
        notice.isHidden = false
        notice.text = message
        if !persistent {
            let hide = DispatchWorkItem { [weak self] in self?.notice.isHidden = true }
            hideNotice = hide
            DispatchQueue.main.asyncAfter(deadline:.now()+1.7,execute:hide)
        }
    }

    private func render() {
        guard let engine else { return }
        guard !busy else { dirty = true; return }
        dirty = false
        busy = true
        var pose = edit
        if let reveal {
            let t = min(1,Float((CACurrentMediaTime()-reveal.start)/0.44))
            let progress = t*t*(3-2*t)
            let start = reveal.from
            func blend(_ a: Float, _ b: Float) -> Float { a+(b-a)*progress }
            let opening = start.mode == .flat
            pose.yaw = blend(opening ? 0 : start.yaw,edit.yaw)
            pose.pitch = blend(opening ? 0 : start.pitch,edit.pitch)
            pose.scale = blend(opening ? 1 : start.scale,edit.scale)
            pose.relief = blend(opening ? 0 : start.relief,edit.relief)
            pose.overlay = blend(start.overlay,edit.overlay)
            if t >= 1 { self.reveal = nil }
        }
        let state = pose, edge = enlarged ? 1800 : 1200
        worker.async { [weak self] in
            let result = try? engine.render(state,maxEdge:edge)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                guard let result else { self.failed(); return }
                self.rendered = UIImage(cgImage:result)
                if self.spinner.isAnimating {
                    self.spinner.stopAnimating()
                    self.notice.isHidden = true
                    self.preview.alpha = 1
                    self.refresh()
                }
                self.updatePreview()
                if self.dirty { self.render() }
                else if self.reveal != nil {
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.012) { [weak self] in
                        guard let self, self.reveal != nil, !self.busy else { return }
                        self.render()
                    }
                }
            }
        }
    }

    private func updatePreview() {
        preview.image = comparing ? original : rendered ?? original
        if edit.mode == .flat { background.image = rendered ?? original }
        updateComparison()
        view.setNeedsLayout()
    }

    private func export(_ sharing: Bool) {
        guard let engine, !saving else { return }
        comparing = false
        updatePreview()
        stopSpin()
        saving = true
        refresh()
        feedback(L10n.string("vault.depth_editor.rendering", table: .vault),persistent:true)
        let state = edit, usePNG = png
        worker.async { [weak self] in
            let cg = try? engine.render(state,maxEdge:4096)
            let image = cg.map { UIImage(cgImage:$0) }
            let data = usePNG ? image?.pngData() : image?.jpegData(compressionQuality:0.96)

            DispatchQueue.main.async {
                guard let self else { return }
                guard let data else { self.finishSave(nil); return }
                if sharing {
                    self.saving = false
                    self.refresh()
                    self.notice.isHidden = true
                    guard let image else { self.finishSave(nil); return }
                    let file = DraftFile(name:usePNG ? "Depth.png" : "Depth.jpg",mime:usePNG ? "image/png" : "image/jpeg",bytes:data)
                    let vc = ReplyShareController(picture:.init(preview:image,file:file))
                    self.present(vc,animated:true)
                } else {
                    PHPhotoLibrary.requestAuthorization(for:.addOnly) { [weak self] status in
                        guard status == .authorized || status == .limited else {
                            DispatchQueue.main.async { self?.finishSave(nil,denied:true) }
                            return
                        }
                        var id: String?
                        PHPhotoLibrary.shared().performChanges {
                            let creation = PHAssetCreationRequest.forAsset()
                            let options = PHAssetResourceCreationOptions()
                            options.originalFilename = usePNG ? "Depth.png" : "Depth.jpg"
                            creation.addResource(with:.photo,data:data,options:options)
                            id = creation.placeholderForCreatedAsset?.localIdentifier
                        } completionHandler: { ok,_ in
                            DispatchQueue.main.async { self?.finishSave(ok ? id : nil) }
                        }
                    }
                }
            }
        }
    }

    private func finishSave(_ identifier: String?, denied: Bool = false) {
        saving = false
        refresh()
        if let identifier {
            onSave?(identifier)
            feedback(L10n.string("vault.depth_editor.saved_to_photos", table: .vault))
        } else {
            feedback(denied ? L10n.string("vault.depth_editor.allow_photos_access_in_settings", table: .vault) : L10n.string("vault.depth_editor.couldn_t_export_try_again", table: .vault))
        }
    }

    private func checkpoint() {
        if comparing { comparing = false; updatePreview() }
        if history.last != edit {
            history.append(edit)
            if history.count > 80 { history.removeFirst() }
        }
        redo.removeAll()
        updateActions()
    }

    private func restore(_ forward: Bool) {
        stopSpin()
        if forward, let state = redo.popLast() {
            history.append(edit)
            edit = state
        } else if !forward, let state = history.popLast() {
            redo.append(edit)
            edit = state
        } else { return }
        refresh()
        render()
    }

    private func changeMode(_ index: Int) {
        guard let mode = DepthEdit.Mode(rawValue:index), edit.mode != mode else { return }
        stopSpin()
        checkpoint()
        if mode != .flat && !UIAccessibility.isReduceMotionEnabled {
            reveal = (edit,CACurrentMediaTime())
        }
        if mode == .cloud && edit.overlay == 0 { edit.overlay = 1 }
        else if edit.mode == .cloud && edit.overlay == 1 { edit.overlay = 0 }
        edit.mode = mode
        comparing = false
        refresh()
        render()
    }

    private func rotate(_ amount: Float) {
        if edit.mode == .flat { changeMode(2) }
        checkpoint()
        edit.yaw += amount
        render()
    }

    private func stopSpin() {
        reveal = nil
        orbit?.invalidate()
        orbit = nil
        updateActions()
    }

    private func toggleSpin() {
        if orbit != nil { stopSpin(); return }
        checkpoint()
        orbit = Timer.scheduledTimer(withTimeInterval:1/30,repeats:true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.edit.yaw += 0.024
            self.render()
        }
        updateActions()
    }

    @objc private func enlarge() {
        guard rendered != nil else { return }
        enlarged.toggle()
        setNeedsStatusBarAppearanceUpdate()
        let hidden = enlarged
        let chrome = [header,back,undo,compare,modes,panel,tools] + [toolTabs?.view].compactMap { $0 }
        UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0 : 0.26,delay:0,options:[.beginFromCurrentState,.curveEaseInOut]) {
            chrome.forEach { $0.alpha = hidden ? 0 : 1 }
            self.background.alpha = hidden ? 0 : 0.76
            self.backdrop.alpha = hidden ? 0 : 1
            self.preview.layer.cornerRadius = hidden ? 0 : 11
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
        }
        render()
    }

    override func accessibilityPerformEscape() -> Bool {
        if enlarged { enlarge() } else { dismiss(animated:true) }
        return true
    }

    @objc private func hold(_ gesture: UILongPressGestureRecognizer) {
        comparing = gesture.state == .began || gesture.state == .changed
        updatePreview()
    }

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        guard !comparing, edit.mode != .flat || activeTool == 5 else { return }
        if gesture.state == .began { stopSpin(); checkpoint(); dragStart = edit }
        let delta = gesture.translation(in:preview)
        let dx = Float(delta.x/max(1,preview.bounds.width))
        let dy = Float(delta.y/max(1,preview.bounds.height))
        if edit.mode == .flat {
            edit.centerX = min(1,max(0,dragStart.centerX-dx))
            edit.centerY = min(1,max(0,dragStart.centerY-dy))
        } else {
            edit.yaw = dragStart.yaw+dx*4
            edit.pitch = min(1.57,max(-1.57,dragStart.pitch+dy*3))
        }
        render()
    }

    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
        guard !comparing else { return }
        if gesture.state == .began { checkpoint(); dragStart = edit }
        if edit.mode == .flat {
            edit.zoom = min(4,max(1,dragStart.zoom*Float(gesture.scale)))
        } else {
            edit.scale = min(3,max(0.18,dragStart.scale*Float(gesture.scale)))
        }
        if gesture.state == .ended { refresh() }
        render()
    }

    private func updateActions() {
        undo.isEnabled = !history.isEmpty
        undo.alpha = history.isEmpty ? 0.4 : 1
        format.menu = UIMenu(children:["PNG","JPEG"].map { name in
            UIAction(title:name,state:(name == "PNG") == png ? .on : .off) { [weak self] _ in
                self?.png = name == "PNG"
                self?.updateActions()
            }
        })
        format.accessibilityValue = png ? "PNG" : "JPEG"
        for b in [share,save,format] {
            b.isEnabled = rendered != nil && engine != nil && !saving
            b.alpha = b.isEnabled ? 1 : 0.5
        }
        let reset = UIAction(title:L10n.string("vault.depth_editor.reset_edits", table: .vault),image:UIImage(icon:"arrow.counterclockwise")) { [weak self] _ in
            guard let self else { return }
            self.stopSpin()
            self.checkpoint()
            self.edit = DepthEdit()
            self.refresh()
            self.render()
        }
        let redoAction = UIAction(title:L10n.string("vault.depth_editor.redo", table: .vault),image:UIImage(icon:"arrow.uturn.forward"),attributes:redo.isEmpty ? .disabled : []) { [weak self] _ in self?.restore(true) }
        var actions = [redoAction,reset]
        if edit.mode != .flat {
            actions.insert(UIAction(title:orbit == nil ? L10n.string("vault.depth_editor.spin", table: .vault) : L10n.string("vault.depth_editor.pause", table: .vault),image:UIImage(icon:orbit == nil ? "play" : "pause")) { [weak self] _ in self?.toggleSpin() },at:0)
            actions.insert(UIAction(title:L10n.string("vault.depth_editor.reset_view", table: .vault),image:UIImage(icon:"viewfinder")) { [weak self] _ in
                guard let self else { return }
                self.stopSpin()
                self.checkpoint()
                self.edit.yaw = 0
                self.edit.pitch = 0
                self.edit.scale = DepthEdit().scale
                self.refresh()
                self.render()
            },at:1)
        }
        options.menu = UIMenu(children:actions)
    }

    private func refresh() {
        updateActions()
        let ready = engine != nil && rendered != nil
        for bar in [modes,tools,panel] {
            bar.isUserInteractionEnabled = ready
            bar.alpha = enlarged ? 0 : (ready ? 1 : 0.52)
        }
        compare.isEnabled = ready
        preview.accessibilityHint = edit.mode == .flat ? L10n.string("accessibility.depth_editor.tap_to_enlarge_hold_for", table: .accessibility) : L10n.string("accessibility.depth_editor.drag_to_rotate_pinch_to", table: .accessibility)
        for (index,button) in modeButtons.enumerated() {
            button.accessibilityTraits = index == edit.mode.rawValue ? [.button,.selected] : .button
            button.setNeedsUpdateConfiguration()
        }
        modes.select(modeButtons[edit.mode.rawValue].frame,animated:true)
        if trackingTool == nil {
            highlightTools(activeTool)
            tools.select(toolButtons[activeTool].frame,animated:true)
        }
        let key = InspectorKey(tool:activeTool,mode:activeTool == 1 ? edit.mode.rawValue : 0)
        let transition = lastInspector != nil && lastInspector != key && panel.window != nil
                         && !UIAccessibility.isReduceMotionEnabled && !enlarged
        lastInspector = key
        if transition {
            // Capture only the departing rows. Keep live glass, album art
            // and the canvas out of the snapshot and resize in one pass.
            if let outgoing = controls.snapshotView(afterScreenUpdates:false) {
                outgoing.frame = controls.frame
                outgoing.isUserInteractionEnabled = false
                outgoing.accessibilityElementsHidden = true
                controlScroll.addSubview(outgoing)
                UIView.animate(withDuration:0.11,delay:0,options:[.curveEaseOut,.allowUserInteraction]) {
                    outgoing.alpha = 0
                } completion:{ _ in outgoing.removeFromSuperview() }
            }
            controls.layer.removeAnimation(forKey:"opacity")
            controls.alpha = 0
        }
        controlScroll.setContentOffset(.zero,animated:false)
        controls.arrangedSubviews.forEach { $0.removeFromSuperview() }
        switch activeTool {
        case 0:
            palette()
            slider("vault.depth.color_strength", id: "color.strength", \.strength)
            let (row,_) = line("vault.depth.brighten_far_areas")
            let toggle = AccentSwitch()
            toggle.accessibilityLabel = L10n.string("vault.depth.brighten_far_areas", table: .vault)
            toggle.accessibilityIdentifier = "depth.far"
            toggle.isOn = edit.farBright
            toggle.addAction(UIAction { [weak self] _ in
                self?.checkpoint()
                self?.edit.farBright.toggle()
                self?.render()
            },for:.valueChanged)
            row.addArrangedSubview(toggle)
            slider("vault.depth.photo_overlay", id: "photo.overlay", \.overlay)
        case 1:
            slider("vault.depth.brightness", id: "brightness", \.brightness,-0.5...0.5)
            slider("vault.depth.contrast", id: "contrast", \.contrast,0.25...2)
            slider("vault.depth.grain", id: "grain", \.grain,0...0.6)
        case 2:
            slider("vault.depth.gradient", id: "slider.gradient", \.gradient,0...2)
            slider("vault.depth.angle", id: "angle", \.angle,-.pi ... .pi)
            slider("vault.depth.offset", id: "offset", \.offset,-1...1)
        case 3:
            slider("vault.depth.amplitude", id: "amplitude", \.wave)
            slider("vault.depth.frequency", id: "frequency", \.frequency,1...32)
            slider("vault.depth.phase", id: "phase", \.phase)
        case 4:
            slider("vault.depth.dot_opacity", id: "dot.opacity", \.dots)
            slider("vault.depth.density", id: "density", \.spacing,8...150)
            slider("vault.depth.radius", id: "radius", \.radius,0.05...0.72)
        default:
            let ratios: [Float] = [0,1,4/5,3/2,16/9,9/16]
            let row = UIStackView()
            row.distribution = .fillEqually
            row.alignment = .center
            for (i,name) in [L10n.string("vault.depth.fit", table: .vault),"1:1","4:5","3:2","16:9","9:16"].enumerated() {
                let b = button("ratio.\(i)",nil,name) {
                    $0.checkpoint()
                    $0.edit.cropRatio = ratios[i]
                    $0.edit.centerX = 0.5
                    $0.edit.centerY = 0.5
                    $0.edit.zoom = 1
                    $0.refresh()
                    $0.render()
                }
                let selected = edit.cropRatio == ratios[i]
                b.setTitle(name,for:.normal)
                b.titleLabel?.font = .face(ofSize:13,weight:.semibold)
                b.setTitleColor(selected ? .black : .white,for:.normal)
                b.backgroundColor = selected ? .white : .clear
                b.layer.cornerRadius = 16
                b.layer.borderWidth = 0
                b.heightAnchor.constraint(equalToConstant:32).isActive = true
                row.addArrangedSubview(b)
            }
            controls.addArrangedSubview(row)
            slider("vault.depth.zoom", id: "zoom", \.zoom,1...4)
            slider("vault.depth.horizontal", id: "horizontal", \.centerX)
            slider("vault.depth.vertical", id: "vertical", \.centerY)
        }
        if edit.mode != .flat && activeTool == 1 {
            controls.arrangedSubviews.last?.removeFromSuperview()
            slider("vault.depth.depth", id: "depth", \.relief,0...1.8)
            if edit.mode == .layers { slider("vault.depth.layers", id: "layers", \.layers,2...20) }
            else { slider("vault.depth.point_size", id: "point.size", \.pointSize,0.4...3) }
        }
        view.setNeedsLayout()
        if transition {
            UIView.animate(withDuration:0.26,delay:0,usingSpringWithDamping:1,initialSpringVelocity:0,
                           options:[.beginFromCurrentState,.allowUserInteraction]) {
                self.view.layoutIfNeeded()
            }
            UIView.animate(withDuration:0.17,delay:0.08,options:[.curveEaseOut,.allowUserInteraction]) {
                self.controls.alpha = 1
            }
        }
    }

    private func line(_ key: String) -> (UIStackView,UILabel) {
        let row = UIStackView()
        row.alignment = .center
        row.spacing = 10
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = .init(top:0,leading:4,bottom:0,trailing:4)
        let label = UILabel()
        label.text = L10n.string(key, table: .vault)
        label.textColor = UIColor(white:0.87,alpha:1)
        label.font = .face(ofSize:14,weight:.medium)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.8
        label.setContentCompressionResistancePriority(.required,for:.horizontal)
        row.addArrangedSubview(label)
        controls.addArrangedSubview(row)
        return (row,label)
    }

    private func slider(_ key: String, id: String, _ path: WritableKeyPath<DepthEdit,Float>,_ range: ClosedRange<Float> = 0...1) {
        let row = DepthAdjustmentRow(name:L10n.string(key, table: .vault))
        controls.addArrangedSubview(row)
        let slider = row.slider
        slider.minimumValue = range.lowerBound
        slider.maximumValue = range.upperBound
        slider.value = edit[keyPath:path]
        slider.accessibilityIdentifier = "depth." + id
        let value = row.value
        func readout(_ v: Float) -> String {
            if path == \.angle { return "\(Int((v*180 / .pi).rounded()))°" }
            if range.upperBound > 5 { return "\(Int(v.rounded()))" }
            return "\(Int((v*100).rounded()))%"
        }
        value.text = readout(slider.value)
        slider.accessibilityValue = value.text
        slider.addAction(UIAction { [weak self] _ in self?.checkpoint() },for:.touchDown)
        slider.addAction(UIAction { [weak self,weak slider] _ in
            guard let self, let slider else { return }
            if !slider.isTracking { self.checkpoint() }
            let v = path == \.layers ? slider.value.rounded() : slider.value
            self.edit[keyPath:path] = v
            value.text = readout(v)
            slider.accessibilityValue = value.text
            self.render()
        },for:.valueChanged)
    }

    private func palette() {
        let names = [L10n.string("vault.depth_editor.mono", table: .vault),L10n.string("vault.depth_editor.orange", table: .vault),L10n.string("vault.depth_editor.blue", table: .vault),L10n.string("vault.depth_editor.spectrum", table: .vault),L10n.string("vault.depth_editor.green", table: .vault),L10n.string("vault.depth_editor.custom", table: .vault)]
        let row = UIStackView()
        row.distribution = .fillEqually
        for (i,name) in names.enumerated() {
            let b = DepthChip()
            b.accessibilityIdentifier = "depth.palette.\(i)"
            b.accessibilityLabel = name
            let caption = UILabel()
            caption.text = name
            caption.font = .face(ofSize:11,weight:.medium)
            caption.textAlignment = .center
            caption.adjustsFontSizeToFitWidth = true
            caption.minimumScaleFactor = 0.8
            caption.textColor = .white.withAlphaComponent(0.82)
            b.swatchTitle = caption
            b.addSubview(caption)
            var swatch = edit
            swatch.palette = i
            let gradient = CAGradientLayer()
            gradient.startPoint = CGPoint(x:0,y:0.5)
            gradient.endPoint = CGPoint(x:1,y:0.5)
            gradient.colors = swatch.colors.map { UIColor(red:CGFloat($0.x),green:CGFloat($0.y),blue:CGFloat($0.z),alpha:1).cgColor }
            gradient.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
            gradient.borderWidth = 0.6
            b.layer.addSublayer(gradient)
            b.gradient = gradient
            if edit.palette == i {
                b.accessibilityTraits.insert(.selected)
                let ring = CALayer()
                ring.name = "ring"
                ring.borderWidth = 2
                ring.borderColor = UIColor.white.cgColor
                ring.cornerRadius = 19
                b.layer.addSublayer(ring)
            }
            b.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                if i == 5 {
                    let picker = UIColorPickerViewController()
                    picker.supportsAlpha = false
                    picker.delegate = self
                    let rgb = self.edit.custom
                    picker.selectedColor = UIColor(red:CGFloat(rgb.x),green:CGFloat(rgb.y),blue:CGFloat(rgb.z),alpha:1)
                    self.present(picker,animated:true)
                } else {
                    self.checkpoint()
                    self.edit.palette = i
                    self.refresh()
                    self.render()
                }
            },for:.touchUpInside)
            row.addArrangedSubview(b)
        }
        controls.addArrangedSubview(row)
    }

    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
        var r: CGFloat = 0,g: CGFloat = 0,b: CGFloat = 0
        guard viewController.selectedColor.getRed(&r,green:&g,blue:&b,alpha:nil) else { return }
        checkpoint()
        edit.palette = 5
        edit.custom = [Float(r),Float(g),Float(b)]
        refresh()
        render()
    }
}

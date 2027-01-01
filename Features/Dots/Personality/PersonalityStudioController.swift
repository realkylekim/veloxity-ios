import UIKit
import AVFAudio
import SwiftUI
import UserNotifications
import AppIntents

// MARK: - PersonalityEditor

struct DotGenome: Equatable {
    static let keys = ["curiosity","creativity","rationality","humor","initiative","exploration","communication","interest","work"]
    static var names:[String] {
        [L10n.string("dots.personality_studio.curiosity", table: .dots), L10n.string("dots.personality_studio.creativity", table: .dots), L10n.string("dots.personality_studio.rationality", table: .dots), L10n.string("dots.personality_studio.humor", table: .dots), L10n.string("dots.personality_studio.initiative", table: .dots), L10n.string("dots.personality_studio.exploration", table: .dots), L10n.string("dots.personality_studio.communication", table: .dots), L10n.string("dots.personality_studio.interests", table: .dots), L10n.string("dots.personality_studio.strategy", table: .dots)]
    }

    private(set) var values:[String:Int]
    init(randomized:Bool = true) {
        values = Dictionary(uniqueKeysWithValues:Self.keys.map { ($0,randomized ? Int.random(in:0...100) : 50) })
    }
    init?(_ raw:[String:Int]?) {
        guard let raw, Self.keys.allSatisfy({ (0...100).contains(raw[$0] ?? -1) }) else { return nil }
        values = raw.filter { Self.keys.contains($0.key) }
    }
    subscript(_ index:Int) -> Int {
        get { values[Self.keys[index]]! }
        set { values[Self.keys[index]] = min(100,max(0,newValue)) }
    }
    var signature:String {
        let high = [L10n.string("dots.dot_personality.curious", table: .dots), L10n.string("dots.personality_studio.inventive", table: .dots), L10n.string("dots.personality_studio.analytical", table: .dots), L10n.string("dots.dot_personality.playful", table: .dots), L10n.string("dots.personality_studio.proactive", table: .dots), L10n.string("dots.personality_studio.adventurous", table: .dots), L10n.string("dots.personality_studio.expressive", table: .dots), L10n.string("dots.personality_studio.scientific", table: .dots), L10n.string("dots.personality_studio.hands_on", table: .dots)]
        let low = [L10n.string("dots.personality_studio.focused", table: .dots), L10n.string("dots.personality_studio.practical", table: .dots), L10n.string("dots.personality_studio.intuitive", table: .dots), L10n.string("dots.personality_studio.serious", table: .dots), L10n.string("dots.personality_studio.responsive", table: .dots), L10n.string("dots.personality_studio.cautious", table: .dots), L10n.string("dots.personality_studio.concise", table: .dots), L10n.string("dots.personality_studio.crafty", table: .dots), L10n.string("dots.personality_studio.methodical", table: .dots)]
        let strongest = Self.keys.indices.filter { abs(self[$0]-50) > 16 }
            .sorted { abs(self[$0]-50) > abs(self[$1]-50) }.prefix(2)
        guard !strongest.isEmpty else { return L10n.string("dots.dot_personality.balanced", table: .dots) }
        return strongest.map { self[$0] > 50 ? high[$0] : low[$0] }.joined(separator:" · ")
    }
    func band(_ axis:Int) -> Int { self[axis] < 34 ? 0 : self[axis] > 66 ? 2 : 1 }
    static func choices(_ axis:Int) -> [String] {
        switch axis {
        case 6: [L10n.string("dots.personality_studio.concise", table: .dots), L10n.string("dots.personality_studio.conversational", table: .dots), L10n.string("dots.dot_personality.detailed", table: .dots)]
        case 7: [L10n.string("dots.personality_studio.craft_making", table: .dots), L10n.string("dots.personality_studio.people_stories", table: .dots), L10n.string("dots.personality_studio.science_discovery", table: .dots)]
        default: [L10n.string("dots.personality_studio.verify_first", table: .dots), L10n.string("dots.personality_studio.plan_in_stages", table: .dots), L10n.string("dots.personality_studio.prototype_early", table: .dots)]
        }
    }
    var workStyle:String {
        [Self.choices(6)[band(6)],Self.choices(8)[band(8)]].joined(separator:" · ")
    }

    // All previews use a single scenario, so edits can be compared directly.
    var portraitText:String {
        let focus = [L10n.string("dots.personality_studio.stick_to_your_brief", table: .dots),L10n.string("dots.personality_studio.ask_a_few_questions", table: .dots),L10n.string("dots.personality_studio.follow_new_leads", table: .dots)][band(0)]
        let method = [L10n.string("dots.personality_studio.proven_ideas", table: .dots),L10n.string("dots.personality_studio.a_fresh_angle", table: .dots),L10n.string("dots.personality_studio.unusual_ideas", table: .dots)][band(1)]
        let reason = [L10n.string("dots.personality_studio.instinct", table: .dots),L10n.string("dots.personality_studio.context", table: .dots),L10n.string("dots.personality_studio.evidence", table: .dots)][band(2)]
        return L10n.format("dots.personality_studio.i_ll_and_use_to", table: .dots, String(describing: focus), String(describing: reason), String(describing: method))
    }
    var example:String {
        let idea = [L10n.string("dots.personality_studio.make_a_pocket_notebook", table: .dots),L10n.string("dots.personality_studio.record_a_family_story", table: .dots),L10n.string("dots.personality_studio.map_the_night_sky", table: .dots)][band(7)]
        let start = [L10n.string("dots.personality_studio.you_could", table: .dots),L10n.string("dots.personality_studio.we_could", table: .dots),L10n.string("dots.personality_studio.tiny_adventure_let_s", table: .dots)][band(3)]
        let detail = [L10n.string("dots.personality_studio.fold_a_page_in_half", table: .dots),L10n.string("dots.personality_studio.start_with_a_childhood_memory", table: .dots),L10n.string("dots.personality_studio.use_a_window_as_your", table: .dots)][band(7)]
        let reply = L10n.format("dots.personality_studio.text", table: .dots, String(describing: start), String(describing: idea))
        return reply + ["",L10n.string("dots.personality_studio.want_to_try", table: .dots)," " + detail][band(6)]
    }
    var behavior:String {
        let first = [L10n.string("dots.personality_studio.i_ll_wait_for_your", table: .dots),L10n.string("dots.personality_studio.i_ll_suggest_a_first", table: .dots),L10n.string("dots.personality_studio.i_ll_draft_a_starting", table: .dots)][band(4)]
        let route = [L10n.string("dots.personality_studio.a_familiar_approach", table: .dots),L10n.string("dots.personality_studio.two_options", table: .dots),L10n.string("dots.personality_studio.a_few_experiments", table: .dots)][band(5)]
        let work = [L10n.string("dots.personality_studio.check_the_facts", table: .dots),L10n.string("dots.personality_studio.outline_milestones", table: .dots),L10n.string("dots.personality_studio.make_a_quick_prototype", table: .dots)][band(8)]
        return L10n.format("dots.personality_studio.then_and_sketch", table: .dots, String(describing: first), String(describing: work), String(describing: route))
    }

}

#if DEBUG
@MainActor func personalityPreview() -> UIViewController { PersonalityEditor(nil) }
#endif

@MainActor func personalDotEditor() -> UIViewController {
    PersonalityEditor(DotGenome(BotProfile.current.dna),personal:true)
}

/// Original template glyphs on the same 24-point grid. The studio mark
/// echoes the flowing ridge lines around the portrait.
@MainActor private enum StudioSymbol {
    case identity, reset, mute, sound

    func image() -> UIImage {
        UIGraphicsImageRenderer(size:CGSize(width:24,height:24)).image { renderer in
            let c = renderer.cgContext
            c.setStrokeColor(UIColor.black.cgColor)
            c.setLineJoin(.round)
            c.setLineCap(.round)
            c.setLineWidth(1.8)
            func move(_ x:CGFloat,_ y:CGFloat) { c.move(to:.init(x:x,y:y)) }
            func line(_ x:CGFloat,_ y:CGFloat) { c.addLine(to:.init(x:x,y:y)) }
            func curve(_ x1:CGFloat,_ y1:CGFloat,_ x2:CGFloat,_ y2:CGFloat,_ x:CGFloat,_ y:CGFloat) {
                c.addCurve(to:.init(x:x,y:y),control1:.init(x:x1,y:y1),control2:.init(x:x2,y:y2))
            }
            switch self {
            case .identity:
                move(3,10); curve(4,2,14,-0.5,19,5)
                move(21,8.8); curve(22,13,20,16.7,19,18)
                move(3,14); curve(3.8,20,11,21.3,12,13)
                move(6.7,9.3); curve(9,3.5,17,5.2,17.6,11)
                curve(18,15.4,15.3,21.3,12.2,22)
                move(6.7,13); curve(6.8,16,9,16,9.3,12)
                curve(9.8,7,15,8.6,14.9,12.3)
                c.setLineWidth(1.55)
            case .reset:
                c.addArc(center:.init(x:12,y:12),radius:8.8,startAngle:3.56,endAngle:8.97,clockwise:false)
                move(3.7,3.7); line(3.7,8.6); line(8.6,8.6)
                move(12,7.6);line(12,12);line(15.4,14)
            case .mute, .sound:
                c.setLineWidth(2.1)
                for (index,height) in [3,9,16,10,4].enumerated() {
                    let x = CGFloat(4+index*4), half = CGFloat(height)/2
                    if self == .sound || abs(x-12) > half+2.6 {
                        move(x,12-half);line(x,12+half)
                    } else {
                        if x-3 > 12-half { move(x,12-half);line(x,x-3) }
                        if x+3 < 12+half { move(x,x+3);line(x,12+half) }
                    }
                }
                if self == .mute { move(3.5,3.5);line(20.5,20.5) }
            }
            c.strokePath()
        }.withRenderingMode(.alwaysTemplate)
    }
}

@MainActor func personalityButton(_ perform:@escaping ()->Void)->UIButton {
    let button = GlyphButton("touchid",L10n.string("dots.personality_studio.personality_studio", table: .dots),action:perform)
    let mark = StudioSymbol.identity.image()
    if button.configuration != nil { button.configuration?.image = mark }
    else { button.setImage(mark,for:.normal) }
    button.accessibilityIdentifier = "dot.traits"
    return button
}

private enum Facet:Int,CaseIterable {
    case mind, feeling, social, autonomy, work
    var axes:[Int] {
        switch self {
        case .mind: [0,1,2]
        case .feeling: [3]
        case .social: [6,7]
        case .autonomy: [4,5]
        case .work: [8]
        }
    }
    var name:String {
        [L10n.string("dots.personality_studio.cognition", table: .dots), L10n.string("dots.personality_studio.expression", table: .dots), L10n.string("dots.personality_studio.social", table: .dots), L10n.string("dots.personality_studio.autonomy", table: .dots), L10n.string("dots.personality_studio.work_style", table: .dots)][rawValue]
    }
    var glyph:String { ["brain","theatermasks","bubble.left.and.bubble.right","safari","hammer"][rawValue] }
    var ink:UIColor {
        [TideTheme.Pigment("4650B8","ACAFFF"),.init("B33849","FF9283"),.init("954674","E89BC5"),
         .init("006B5C","62D4BE"),.init("905219","F6B476")][rawValue].color
    }
}

private func tool(_ symbol:String,_ name:String,_ id:String,action:@escaping ()->Void) -> UIButton {
    let button = PressFeedbackButton(type:.custom)
    button.setImage(UIImage(icon:symbol,withConfiguration:UIImage.SymbolConfiguration(pointSize:18,weight:.medium)),for:.normal)
    button.accessibilityIdentifier = "traits." + id
    button.accessibilityLabel = name
    button.tintColor = TideTheme.ink.color
    button.addAction(UIAction { _ in action() },for:.touchUpInside)
    return button
}

private struct FacetBar:View {
    @Namespace private var namespace
    @State private var selected = Facet.mind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let select:(Facet)->Void

    var body:some View {
        if #available(iOS 26,*) {
            GlassEffectContainer(spacing:18) {
                HStack(spacing:0) {
                    ForEach(Facet.allCases,id:\.rawValue) { item in
                        if item == selected {
                            control(item)
                                .glassEffect(.regular.interactive(),in:.capsule)
                                .glassEffectID("selected",in:namespace)
                                .glassEffectTransition(.matchedGeometry)
                        } else {
                            control(item)
                                .glassEffect(.regular.interactive(),in:.capsule)
                                .glassEffectUnion(id:item.rawValue < selected.rawValue ? "before" : "after",namespace:namespace)
                                .glassEffectTransition(.matchedGeometry)
                        }
                    }
                }
            }
        } else {
            HStack(spacing:0) {
                ForEach(Facet.allCases,id:\.rawValue) { item in control(item) }
            }
            .background(Color(uiColor:.secondarySystemBackground),in:Capsule())
        }
    }

    private func control(_ item:Facet) -> some View {
        let active = selected == item
        return Button {
            guard selected != item else { return }
            withAnimation(reduceMotion ? nil : .spring(duration:0.38,bounce:0.13)) { selected = item }
            select(item)
        } label: {
            HStack(spacing:6) {
                Image(icon:item.glyph).font(.face(size:17,weight:.medium))
                if active {
                    Text(item.name).font(.face(.subheadline,.semibold))
                        .lineLimit(1).minimumScaleFactor(0.72)
                }
            }
            .foregroundStyle(active ? Color(uiColor:item.ink) : Color.primary)
            .padding(.horizontal,active ? 10 : 0)
            .frame(minWidth:44,maxWidth:active ? 154 : 52,minHeight:48)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("traits.facet.\(item.rawValue)")
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Each concentric contour samples the complete genome, including within-band
/// variations from existing profiles.
private final class Spectrum:UIView {
    let portrait = UIImageView()
    var identity = BotProfile()
    private var genome = DotGenome(randomized:false)
    private var active = Facet.mind
    private var previous:DotGenome?
    private var centerPoint:CGPoint { CGPoint(x:bounds.midX,y:bounds.midY) }
    private var radius:CGFloat { min(bounds.height*0.50,bounds.width*0.46) }
    private func point(_ index:Int,_ distance:CGFloat) -> CGPoint {
        let angle = CGFloat(index) * 2 * .pi / 5
        return CGPoint(x:centerPoint.x+sin(angle)*distance,y:centerPoint.y-cos(angle)*distance)
    }
    override init(frame:CGRect) {
        super.init(frame:frame)
        backgroundColor = .clear
        contentMode = .redraw
        addSubview(portrait)
        portrait.layer.shadowOpacity = 0.16
        portrait.layer.shadowOffset = .init(width:0,height:6)
        portrait.layer.shadowRadius = 7
        isAccessibilityElement = true
        accessibilityLabel = L10n.string("accessibility.personality_studio.personality_spectrum", table: .accessibility)
        accessibilityTraits = .image
        registerForTraitChanges([UITraitUserInterfaceStyle.self,UITraitAccessibilityContrast.self]) { (view:Spectrum,_) in view.setNeedsDisplay() }
        NotificationCenter.default.addObserver(self,selector:#selector(motion),name:UIAccessibility.reduceMotionStatusDidChangeNotification,object:nil)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        portrait.bounds.size = CGSize(width:radius*0.99,height:radius*0.99)
        portrait.center = centerPoint
    }
    func show(_ next:DotGenome,_ item:Facet,comparison:DotGenome?) {
        active = item
        previous = comparison
        let changed = genome != next || portrait.image == nil
        let identityChoice = next.band(7)-1
        genome = next
        accessibilityValue = next.signature
        setNeedsDisplay()
        guard changed else { return }
        let gaze = next[0] + next[5] - 100 + identityChoice*36
        let turn = min(4,abs(gaze)/18)
        let pose = identity.character != .cloud || turn == 0 ? 0 : gaze < 0 ? turn : turn+5
        portrait.image = identity.avatar(size:126,pose:pose,warmth:(next[3]-next[2])/20,sheen:(next[6]+next[1]-100)/20)
        let stretch = CGFloat(next[1] - next[2])/550
        let lift = CGFloat(next[4]-50)/500
        let tilt = CGFloat(next[3]-50)/260 + CGFloat(next[7]-50)/700
        UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0 : 0.34,delay:0,usingSpringWithDamping:0.66,initialSpringVelocity:0.3,options:[.beginFromCurrentState,.allowUserInteraction]) {
            self.portrait.transform = CGAffineTransform(rotationAngle:tilt).scaledBy(x:1+stretch,y:1-stretch+lift)
        }
        motion()
    }
    @objc private func motion() {
        portrait.layer.removeAnimation(forKey:"breath")
        portrait.layer.removeAnimation(forKey:"eyes")
        guard !UIAccessibility.isReduceMotionEnabled,!ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let breath = CABasicAnimation(keyPath:"position.y")
        breath.byValue = -2 - CGFloat(genome[4])/24
        breath.duration = 2.1 - Double(genome[8])/100
        breath.autoreverses = true
        breath.repeatCount = .infinity
        breath.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
        portrait.layer.add(breath,forKey:"breath")
        guard identity.character == .cloud, let base = portrait.image?.cgImage else { return }
        let blink = CAKeyframeAnimation(keyPath:"contents")
        let eyes = identity.avatar(size:126,pose:genome[3] > 60 ? 12 : 11,warmth:(genome[3]-genome[2])/20,sheen:(genome[6]+genome[1]-100)/20)
        blink.values = [base,eyes.cgImage ?? base,base]
        blink.keyTimes = [0,0.91,0.95]
        blink.calculationMode = .discrete
        blink.duration = 4.2 - Double(genome[3])*0.02
        blink.repeatCount = .infinity
        portrait.layer.add(blink,forKey:"eyes")
    }
    override func draw(_ rect:CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setLineJoin(.round)
        func vertices(_ dna:DotGenome) -> [CGPoint] {
            Facet.allCases.map { facet in
                let mean = CGFloat(facet.axes.reduce(0) { $0+dna[$1] }) / CGFloat(facet.axes.count)
                return point(facet.rawValue,radius*(0.57+mean*0.0026))
            }
        }
        func polygon(_ points:[CGPoint],_ color:UIColor,_ width:CGFloat) {
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(width)
            ctx.addLines(between:points)
            ctx.closePath()
            ctx.strokePath()
        }
        let ink = active.ink
        let dots = vertices(genome)
        let grid = TideTheme.ink.color.withAlphaComponent(0.15)
        for scale in [0.55,0.69,0.83] as [CGFloat] {
            polygon((0..<5).map { point($0,radius*scale) },grid,0.65)
        }
        for i in 0..<5 {
            ctx.move(to:centerPoint)
            ctx.addLine(to:point(i,radius*0.84))
            ctx.strokePath()
        }
        // Harmonic contours form a continuous fingerprint around the avatar.
        let genes = DotGenome.keys.indices.map { CGFloat(genome[$0]-50)/50 }
        for ring in 0...12 {
            let t = CGFloat(ring)/12
            for n in 0...160 {
                let a = CGFloat(n)*CGFloat.pi/80
                var wave = 0.08*sin(3*a+4*t)+0.045*cos(5*a-2*t)
                for (j,g) in genes.enumerated() { wave += g*0.036*sin(CGFloat(j+1)*a+CGFloat(j)*t) }
                let r = radius*(0.51+t*0.34+0.13*tanh(wave/0.13))
                let p = CGPoint(x:centerPoint.x+cos(a)*r,y:centerPoint.y+sin(a)*r)
                if n == 0 { ctx.move(to:p) } else { ctx.addLine(to:p) }
            }
            ctx.closePath()
            ctx.setStrokeColor(ink.withAlphaComponent(0.16+0.28*sin(.pi*t)).cgColor)
            ctx.setLineWidth(0.85)
            ctx.strokePath()
        }
        if let previous {
            ctx.setLineDash(phase:0,lengths:[3,3])
            polygon(vertices(previous),TideTheme.ink.color,1.4)
            ctx.setLineDash(phase:0,lengths:[])
        }
        polygon(dots,ink,1.6)
        for (i,dot) in dots.enumerated() {
            let size:CGFloat = i == active.rawValue ? 5 : 3
            ctx.setFillColor(ink.cgColor)
            ctx.fillEllipse(in:.init(x:dot.x-size,y:dot.y-size,width:size*2,height:size*2))
        }
    }
}

/// The further the finger moves above the curve, the finer each horizontal
/// step becomes. Snap only during coarse scrubbing, keeping every step reachable.
final class TraitCurve:UIControl {
    var amount = 50 { didSet { setNeedsDisplay() } }
    private var raw:CGFloat = 50
    private var velocity:CGFloat = 0
    private var attraction:CGFloat = 0
    private var last:CGPoint = .zero
    private let handle = UIVisualEffectView(effect:nil)
    private var width:CGFloat { max(1,bounds.width-34) }
    init(_ index:Int,_ ink:UIColor) {
        super.init(frame:.zero)
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityLabel = DotGenome.names[index]
        accessibilityIdentifier = "trait." + DotGenome.keys[index]
        accessibilityHint = L10n.string("accessibility.personality_studio.slide_upward_while_dragging_for", table: .accessibility)
        tintColor = ink
        handle.bounds.size = .init(width:30,height:30)
        handle.isAccessibilityElement = false
        if #available(iOS 26,*) {
            let glass = UIGlassEffect(style:.clear)
            glass.isInteractive = true
            handle.effect = glass
            handle.cornerConfiguration = .capsule()
        } else {
            handle.backgroundColor = ink
            handle.layer.cornerRadius = 15
        }
        addSubview(handle)
        heightAnchor.constraint(equalToConstant:46).isActive = true
        let pan = UIPanGestureRecognizer(target:self,action:#selector(drag))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(tapped)))
    }
    required init?(coder:NSCoder) { fatalError() }
    override func gestureRecognizerShouldBegin(_ gestureRecognizer:UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let v = pan.velocity(in:self)
        return abs(v.x) > abs(v.y)
    }
    override func accessibilityIncrement() { step(amount+1) }
    override func accessibilityDecrement() { step(amount-1) }
    private func step(_ value:Int) {
        sendActions(for:.editingDidBegin)
        update(CGFloat(value),snap:false)
        sendActions(for:.editingDidEnd)
    }
    private func update(_ value:CGFloat,snap:Bool) {
        raw = max(0,min(100,value))
        let detent = (raw/25).rounded()*25
        let next = Int((snap && abs(raw-detent)<2 ? detent : raw).rounded())
        guard next != amount else { return }
        if next%25 == 0 || amount/10 != next/10 {
            let emphasis:CGFloat = next == 50 ? 1 : next%25 == 0 ? 0.72 : 0.32
            TouchFeedback.shared.play(next%25 == 0 ? .traitSnap : .traitTick,
                velocity:velocity,distance:emphasis*130,acceleration:emphasis*emphasis*8000)
        }
        amount = next
        sendActions(for:.valueChanged)
    }
    @objc private func tapped(_ tap:UITapGestureRecognizer) {
        step(Int(((tap.location(in:self).x-17)*100/width).rounded()))
    }
    @objc private func drag(_ pan:UIPanGestureRecognizer) {
        let p = pan.location(in:self)
        velocity = pan.velocity(in:self).x
        switch pan.state {
        case .began:
            sendActions(for:.editingDidBegin)
            let travel = pan.translation(in:self).x
            let offset = p.x-travel-handle.center.x
            update(abs(offset) < 19 ? CGFloat(amount)+travel*100/width : (p.x-17)*100/width,snap:true)
            if !UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration:0.17,delay:0,options:[.allowUserInteraction,.beginFromCurrentState]) {
                    self.handle.transform = .init(scaleX:1.13,y:1.09)
                }
            }
        case .changed:
            let gain = 1 / (1+pow(max(0,-p.y)/48,2))
            update(raw+(p.x-last.x)*gain*100/width,snap:gain>0.9)
            if !UIAccessibility.isReduceMotionEnabled {
                attraction += 0.31*(tanh(velocity/610)-attraction)
                let strain = abs(attraction)
                handle.transform = .init(scaleX:1.10+strain*0.20,y:1.10-strain*0.085)
                setNeedsDisplay()
            }
        default:
            let release = abs(attraction)
            if pan.state == .ended {
                TouchFeedback.shared.play(.traitRelease,velocity:velocity,distance:release*130)
            }
            UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0 : 0.38,delay:0,
                usingSpringWithDamping:0.73-0.12*release,initialSpringVelocity:0.5+1.8*release,
                options:[.allowUserInteraction,.beginFromCurrentState]) { self.handle.transform = .identity }
            attraction = 0
            velocity = 0
            setNeedsDisplay()
            sendActions(for:pan.state == .ended ? .editingDidEnd : .touchCancel)
        }
        last = p
    }
    override func draw(_ rect:CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let peak = CGFloat(amount)/100
        ctx.setLineCap(.round)
        // Keep a consistent 6 pt pitch. The two shoulders lean toward
        // the lens, leaving its centre clear enough to see refracted ticks.
        let count = max(20,Int((width/60).rounded())*10)
        for i in 0...count {
            let t = CGFloat(i)/CGFloat(count)
            let distance = (t-peak)*width
            let u = distance + 6*attraction
            let pull = exp(-pow(u/37,2))
            let shoulders = exp(-pow((abs(u)-22)/15,2))
            let lens = exp(-pow(distance/14,2))
            let x = 17+t*width-distance*0.16*pull
            let h = 1.8 + (i%5 == 0 ? 2.8 : 0) + shoulders*(6.8+2.5*abs(attraction)) + 1.7*pull
            let alpha:CGFloat = (t <= peak ? 0.88 : 0.42) * (1-0.68*lens)
            let ink = t <= peak ? (tintColor ?? .label) : TideTheme.reply.color
            ctx.setStrokeColor(ink.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(i%5 == 0 ? 1.75 : 1.35)
            ctx.move(to:.init(x:x,y:bounds.midY-h))
            ctx.addLine(to:.init(x:x,y:bounds.midY+h))
            ctx.strokePath()
        }
        handle.center = .init(x:17+peak*width,y:bounds.midY)
    }
}

/// A short, locally synthesized two-note signature. Never reconfigure the
/// voice session, and only play when the user has enabled studio audio.
private actor StudioChime {
    private var player:AVAudioPlayer?
    func stop() { player?.stop() }
    func play(_ genes:[Int]) {
        let frequency = 220 + Double(genes[0]+genes[1]+genes[3]+genes[7])
        let count = 5000 - genes[8]*14
        let interval = [1.2,1.25,1.5][genes[6] < 34 ? 0 : genes[6] > 66 ? 2 : 1]
        var bytes = Data("RIFF".utf8)
        func word(_ n:Int) {
            bytes.append(UInt8(truncatingIfNeeded:n))
            bytes.append(UInt8(truncatingIfNeeded:n >> 8))
        }
        func number(_ n:Int) { word(n); word(n >> 16) }
        number(36+count*2)
        bytes.append(Data("WAVEfmt ".utf8))
        number(16); word(1); word(1); number(22050); number(44100); word(2); word(16)
        bytes.append(Data("data".utf8)); number(count*2)
        for i in 0..<count {
            let t = Double(i)/Double(count)
            let phase = Double(i)*frequency*2*Double.pi/22050
            let note = sin(phase) + t*sin(interval*phase)
            word(Int(note * min(1,t*30) * pow(1-t,2) * 6000))
        }
        player = try? AVAudioPlayer(data:bytes)
        player?.play()
    }
}

final class PersonalityEditor:StudioPage, UIScrollViewDelegate {
    private let bar = UIView()
    private weak var cancelControl:UIButton?
    private var headerPins:[NSLayoutConstraint] = []
    private var headerRail:DuoActionRail?
    private var displayedLock:Bool?
    private let bottomBar = UIToolbar()
    private weak var saveControl:UIButton?
    private weak var studioTitle:UILabel?
    override var fixedHeader:UIView? { bar }
    private let spectrum = Spectrum()
    private let signature = label("",.title)
    private let descriptionLine = label("",.caption,color:TideTheme.reply)
    private let example = label("",.prompt)
    private let behavior = label("",.caption,color:TideTheme.reply)
    private let controls = UIStackView()
    private let facetName = label("",.prompt)
    private let dotID:String?
    private let personal:Bool
    private let accept:((DotGenome)->Void)?
    private var genome:DotGenome
    private let original:DotGenome
    private var active = Facet.mind
    private var locked = Set<Facet>()
    private var past:[DotGenome] = []
    private var future:[DotGenome] = []
    private var comparing = false
    private var audible = false
    private var lastSound:TimeInterval = 0
    private let chime = StudioChime()
    private var render:[(DotGenome)->Void] = []
    private var reveal:Task<Void,Never>?

    private lazy var undo = tool("arrow.uturn.backward",L10n.string("dots.personality_studio.undo", table: .dots),"undo") { [weak self] in self?.navigate(back:true) }
    private lazy var redo = tool("arrow.uturn.forward",L10n.string("dots.personality_studio.redo", table: .dots),"redo") { [weak self] in self?.navigate(back:false) }
    private lazy var restore:UIBarButtonItem = {
        let item = UIBarButtonItem(image:StudioSymbol.reset.image(),primaryAction:UIAction { [weak self] _ in
            guard let self else { return }
            self.change(self.original)
        })
        item.accessibilityLabel = L10n.string("accessibility.personality_studio.restore_original", table: .accessibility)
        item.accessibilityIdentifier = "traits.restore"
        item.tintColor = TideTheme.ink.color
        return item
    }()
    private lazy var compare = tool("rectangle.split.2x1",L10n.string("dots.personality_studio.compare_original", table: .dots),"compare") { [weak self] in
        guard let self else { return }
        comparing.toggle()
        refreshTraits()
    }
    private let latch = UIImageView()
    private let skillMark = UIImageView()
    private lazy var lock:UIButton = {
        let button = PressFeedbackButton(type:.custom)
        button.accessibilityIdentifier = "traits.lock"
        button.addAction(UIAction { [weak self] _ in
            self?.toggleLock()
        },for:.touchUpInside)
        return button
    }()
    private func toggleLock() {
        if locked.contains(active) { locked.remove(active) } else { locked.insert(active) }
        TouchFeedback.shared.play(.detent)
        refreshTraits()
    }
    private lazy var sound = tool("speaker.slash",L10n.string("dots.personality_studio.studio_sound", table: .dots),"sound") { [weak self] in
        guard let self else { return }
        audible.toggle()
        if audible { playTone() } else { Task { await self.chime.stop() } }
        refreshTraits()
    }
    private lazy var shuffle = tool("shuffle",L10n.string("dots.personality_studio.randomize_personality", table: .dots),"shuffle") { [weak self] in self?.randomize() }

    init(_ existing:DotGenome?,dotID:String? = nil,identity:BotProfile? = nil,personal:Bool = false,accept:((DotGenome)->Void)? = nil) {
        self.dotID = dotID
        self.personal = personal
        self.accept = accept
        genome = existing ?? DotGenome(randomized:false)
        original = genome
        super.init(nibName:nil,bundle:nil)
        spectrum.identity = identity ?? (personal ? BotProfile.current : BotProfile())
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width:490,height:840)
    }
    required init?(coder:NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        placeTools()
        stack.spacing = 8
        controls.axis = .vertical
        controls.spacing = 6
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (editor:PersonalityEditor,_) in
            editor.relight(editor.comparing ? editor.original : editor.genome)
        }
        let height = spectrum.heightAnchor.constraint(equalTo:spectrum.widthAnchor,multiplier:0.62)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([height,spectrum.heightAnchor.constraint(greaterThanOrEqualToConstant:180),
                                     spectrum.heightAnchor.constraint(lessThanOrEqualToConstant:232)])
        for line in [signature,descriptionLine] {
            line.textAlignment = .center
            line.accessibilityIdentifier = line === signature ? "traits.signature" : "traits.description"
        }
        descriptionLine.numberOfLines = 2
        descriptionLine.lineBreakMode = .byTruncatingTail
        let twoLines = descriptionLine.heightAnchor.constraint(equalToConstant:2*ceil(descriptionLine.font.lineHeight))
        twoLines.isActive = true
        descriptionLine.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { [weak twoLines] (line:UILabel,_) in
            twoLines?.constant = 2*ceil(line.font.lineHeight)
        }
        var material = UIButton.Configuration.tideGlass()
        material.cornerStyle = .capsule
        material.contentInsets = .zero
        lock.configuration = material
        lock.install(latch)
        latch.isUserInteractionEnabled = false
        latch.contentMode = .center
        latch.preferredSymbolConfiguration = .init(pointSize:18,weight:.medium)
        latch.pinEdges(to:lock)
        lock.heightAnchor.constraint(equalToConstant:44).isActive = true
        let section = UIStackView(arrangedSubviews:[facetName,lock])
        lock.widthAnchor.constraint(equalToConstant:44).isActive = true
        section.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
        facetName.accessibilityTraits = .header
        let rule = UIView()
        rule.backgroundColor = .separator
        rule.heightAnchor.constraint(equalToConstant:0.5).isActive = true
        let prompt = label(L10n.string("dots.personality_studio.i_have_an_hour_what", table: .dots),.caption,color:TideTheme.reply)
        example.accessibilityIdentifier = "traits.example"
        behavior.accessibilityIdentifier = "traits.behavior"
        for row in [spectrum,signature,descriptionLine,rule,section,controls,prompt,example,behavior] {
            stack.addArrangedSubview(row)
        }
        if personal || dotID != nil {
            let companion = PressFeedbackButton(type:.custom)
            let title = L10n.string("dots.personality_studio.companion_skills", table: .dots)
            companion.accessibilityLabel = title
            companion.accessibilityIdentifier = "traits.companion"
            let heading = label(title,.list)
            heading.adjustsFontForContentSizeCategory = true
            let open = UIVisualEffectView(effect:glassMaterial(interactive:true))
            if #available(iOS 26,*) { open.cornerConfiguration = .capsule() }
            else { open.backgroundColor = .secondarySystemFill; open.layer.cornerRadius = 22 }
            open.clipsToBounds = true
            let arrow = UIImageView(image:UIImage(icon:"chevron.forward",withConfiguration:UIImage.SymbolConfiguration(pointSize:14,weight:.semibold)))
            arrow.tintColor = .label
            arrow.contentMode = .center
            open.contentView.install(arrow)
            arrow.pinEdges(to:open.contentView)
            skillMark.contentMode = .center
            let content = UIStackView(arrangedSubviews:[skillMark,heading,open])
            content.isUserInteractionEnabled = false
            content.accessibilityElementsHidden = true
            content.alignment = .center
            content.spacing = 12
            let hairline = UIView()
            hairline.backgroundColor = .separator
            hairline.isUserInteractionEnabled = false
            companion.install(hairline)
            companion.install(content)
            NSLayoutConstraint.activate([
                hairline.topAnchor.constraint(equalTo:companion.topAnchor),
                hairline.heightAnchor.constraint(equalToConstant:0.5),
                hairline.leadingAnchor.constraint(equalTo:companion.leadingAnchor),
                hairline.trailingAnchor.constraint(equalTo:companion.trailingAnchor),
                content.topAnchor.constraint(equalTo:hairline.bottomAnchor,constant:14),
                content.bottomAnchor.constraint(equalTo:companion.bottomAnchor,constant:-6),
                content.leadingAnchor.constraint(equalTo:companion.leadingAnchor),
                content.trailingAnchor.constraint(equalTo:companion.trailingAnchor),
                skillMark.widthAnchor.constraint(equalToConstant:32),
                open.heightAnchor.constraint(equalToConstant:44),
                open.widthAnchor.constraint(equalToConstant:44)
            ])
            companion.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                TouchFeedback.shared.play(.expand)
                let pane = CompanionPane(id:dotID ?? CompanionRuntime.primary,cloud:dotID != nil,api:api)
                self.present(UIHostingController(rootView:pane.typed()),animated:true)
            },for:.touchUpInside)
            stack.addArrangedSubview(companion)
            stack.setCustomSpacing(22,after:behavior)
        }
        stack.setCustomSpacing(18,after:descriptionLine)
        stack.setCustomSpacing(20,after:controls)
        stack.setCustomSpacing(12,after:example)
        scroll.delaysContentTouches = false
        buildControls()
        refreshTraits()
    }
    override func viewDidDisappear(_ animated:Bool) {
        super.viewDidDisappear(animated)
        reveal?.cancel()
        Task { await self.chime.stop() }
    }

    private static let reverseInk = UIColor { $0.userInterfaceStyle == .dark ? .black : .white }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        positionHeader()
    }

    private func positionHeader() {
        guard let close = cancelControl,let done = saveControl else { return }
        let rail = DuoActionRail.media(in:view)
        guard headerPins.isEmpty || rail != headerRail else { return }
        headerRail = rail
        NSLayoutConstraint.deactivate(headerPins)
        if let rail {
            headerPins = rail.constraints(in:view,first:close,second:done)
        } else {
            headerPins = [close.leadingAnchor.constraint(equalTo:bar.leadingAnchor),
                          done.trailingAnchor.constraint(equalTo:bar.trailingAnchor),
                          close.centerYAnchor.constraint(equalTo:bar.centerYAnchor),
                          done.centerYAnchor.constraint(equalTo:bar.centerYAnchor)]
        }
        NSLayoutConstraint.activate(headerPins)
    }

    private func placeTools() {
        let saving = dotID != nil || personal
        let close = tool("xmark",L10n.string("dots.dot_journal_sheets.cancel", table: .dots),"cancel") { [weak self] in self?.dismiss(animated:true) }
        let done = tool(saving ? "checkmark":"arrow.right",saving ? L10n.string("dots.dot_journal_sheets.save", table: .dots):L10n.string("dots.personality_studio.continue", table: .dots),"save") { [weak self] in self?.finish() }
        saveControl = done
        let heading = label(L10n.string("dots.personality_studio.personality_studio", table: .dots),.list)
        studioTitle = heading
        heading.textAlignment = .center
        heading.numberOfLines = 1
        heading.adjustsFontSizeToFitWidth = true
        heading.minimumScaleFactor = 0.62
        heading.accessibilityTraits = .header
        heading.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        bar.install(heading)
        cancelControl = close
        for button in [close,done] {
            let primary = button === done
            var glass = UIButton.Configuration.tideGlass(primary:primary)
            glass.image = button.image(for:.normal)
            glass.cornerStyle = .capsule
            glass.contentInsets = .zero
            glass.baseForegroundColor = primary ? Self.reverseInk : .label
            if primary {
                glass.baseBackgroundColor = .label
                glass.imageColorTransformer = UIConfigurationColorTransformer { _ in Self.reverseInk }
            }
            button.configuration = glass
            view.install(button)
            button.widthAnchor.constraint(equalToConstant:44).isActive = true
            button.heightAnchor.constraint(equalToConstant:44).isActive = true
        }
        NSLayoutConstraint.activate([
            heading.centerXAnchor.constraint(equalTo:bar.centerXAnchor),
            heading.centerYAnchor.constraint(equalTo:bar.centerYAnchor),
            heading.widthAnchor.constraint(lessThanOrEqualTo:bar.widthAnchor,constant:-100)
        ])
        positionHeader()
        func item(_ button:UIButton) -> UIBarButtonItem {
            button.widthAnchor.constraint(equalToConstant:44).isActive = true
            button.heightAnchor.constraint(equalToConstant:44).isActive = true
            return UIBarButtonItem(customView:button)
        }
        shuffle.setPreferredSymbolConfiguration(.init(pointSize:22,weight:.bold),forImageIn:.normal)
        let shuffleItem = item(shuffle)
        let space = UIBarButtonItem.flexibleSpace
        bottomBar.items = [space(),item(undo),item(redo),shuffleItem,item(compare),restore,item(sound),space()]
        let categories = UIHostingController(rootView:FacetBar { [weak self] item in
            guard let self else { return }
            active = item
            buildControls()
            refreshTraits()
            TouchFeedback.shared.play(.detent)
            if !UIAccessibility.isReduceMotionEnabled {
                UIView.transition(with:controls,duration:0.2,options:[.transitionCrossDissolve,.allowUserInteraction],animations:nil)
            }
            UIAccessibility.post(notification:.layoutChanged,argument:facetName)
        })
        addChild(categories)
        categories.view.backgroundColor = .clear
        categories.safeAreaRegions = []
        view.install(categories.view)
        categories.didMove(toParent:self)
        view.install(bottomBar)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            categories.view.topAnchor.constraint(equalTo:bar.bottomAnchor,constant:2),
            categories.view.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            categories.view.widthAnchor.constraint(equalTo:bar.widthAnchor),
            categories.view.heightAnchor.constraint(equalToConstant:54),
            bottomBar.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            bottomBar.widthAnchor.constraint(equalTo:safe.widthAnchor),
            bottomBar.bottomAnchor.constraint(equalTo:safe.bottomAnchor,constant:-5),
            bottomBar.heightAnchor.constraint(equalToConstant:58)
        ])
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.contentInset = .init(top:114,left:0,bottom:0,right:0)
        scroll.verticalScrollIndicatorInsets = .init(top:114,left:0,bottom:0,right:0)
        scroll.setContentOffset(CGPoint(x:0,y:-114),animated:false)
        scroll.tideEdges(top:[bar,categories.view],bottom:[bottomBar])
        if #available(iOS 26,*) { scroll.bottomEdgeEffect.isHidden = false }
        scroll.delegate = self
    }

    func scrollViewDidScroll(_ scrollView:UIScrollView) {
        let travel = scrollView.contentOffset.y+scrollView.adjustedContentInset.top
        studioTitle?.alpha = max(0,min(1,1-(travel-18)/42))
    }

    // A single continuous field beneath the content and the system glass.
    // Derive its hue from the current DNA without changing the character dye.
    private func relight(_ dna:DotGenome) {
        let traits = traitCollection
        let dark = traits.userInterfaceStyle == .dark
        let hue = CGFloat(212 + (dna[1]-dna[2])/3 + (dna[7]-50)/2 - (dna[3]-50)/3)/360
        let strength = CGFloat(dna[0]+dna[4]+dna[5])/300
        let tone = UIColor(hue:hue,saturation:dark ? 0.085+strength*0.10 : 0.012+strength*0.043,
                           brightness:dark ? 0.055+strength*0.046 : 0.995,alpha:1)
        UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0 : 0.24,delay:0,options:[.beginFromCurrentState,.allowUserInteraction]) {
            self.view.backgroundColor = tone
        }
    }

    private func buildControls() {
        render.removeAll()
        controls.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for axis in active.axes {
            if axis < 6 { addCurve(axis) } else { addChoices(axis) }
        }
    }

    private func addCurve(_ axis:Int) {
        let left = [L10n.string("dots.personality_studio.focused", table: .dots), L10n.string("dots.personality_studio.practical", table: .dots), L10n.string("dots.personality_studio.intuitive", table: .dots), L10n.string("dots.personality_studio.serious", table: .dots), L10n.string("dots.personality_studio.responsive", table: .dots), L10n.string("dots.personality_studio.cautious", table: .dots)]
        let right = [L10n.string("dots.personality_studio.inquisitive", table: .dots), L10n.string("dots.personality_studio.inventive", table: .dots), L10n.string("dots.personality_studio.analytical", table: .dots), L10n.string("dots.dot_personality.playful", table: .dots), L10n.string("dots.personality_studio.proactive", table: .dots), L10n.string("dots.personality_studio.adventurous", table: .dots)]
        let low = label(left[axis],.meta,color:TideTheme.reply)
        let high = label(right[axis],.meta,color:TideTheme.reply)
        let title = label(DotGenome.names[axis],.list)
        let captions = UIStackView(arrangedSubviews:[low,title,high])
        captions.alignment = .center
        captions.spacing = 4
        high.textAlignment = .right
        title.textAlignment = .center
        low.widthAnchor.constraint(equalTo:high.widthAnchor).isActive = true
        title.widthAnchor.constraint(equalTo:captions.widthAnchor,multiplier:0.38).isActive = true
        captions.accessibilityElementsHidden = true
        let curve = TraitCurve(axis,active.ink)
        curve.accessibilityHint = L10n.format("accessibility.personality_studio.from_to_slide_upward_while", table: .accessibility, String(describing: left[axis]), String(describing: right[axis]))
        var start:DotGenome?
        curve.addAction(UIAction { [weak self] _ in start = self?.genome },for:.editingDidBegin)
        curve.addAction(UIAction { [weak self,weak curve] _ in
            guard let self,let curve else { return }
            genome[axis] = curve.amount
            refreshTraits()
            playTone()
        },for:.valueChanged)
        curve.addAction(UIAction { [weak self] _ in
            guard let self,let start,start != genome else { return }
            past.append(start)
            future.removeAll()
            refreshTraits()
        },for:.editingDidEnd)
        curve.addAction(UIAction { [weak self] _ in
            guard let self,let start else { return }
            genome = start
            refreshTraits()
        },for:.touchCancel)
        controls.addArrangedSubview(captions)
        controls.setCustomSpacing(0,after:captions)
        controls.addArrangedSubview(curve)
        render.append { dna in
            curve.amount = dna[axis]
            curve.accessibilityValue = "\(dna[axis])"
        }
    }

    private func addChoices(_ axis:Int) {
        let title = label(DotGenome.names[axis],.list)
        controls.addArrangedSubview(title)
        let row = UIStackView()
        row.distribution = .fillEqually
        row.spacing = 6
        let icons = [["text.alignleft","bubble.left.and.bubble.right","text.justify"],
                     ["scissors","book","atom"],["checkmark.seal","list.number","hammer"]][axis-6]
        for (i,name) in DotGenome.choices(axis).enumerated() {
            let b = PressFeedbackButton(type:.custom)
            b.accessibilityIdentifier = "traits.\(DotGenome.keys[axis]).\(i)"
            b.accessibilityLabel = name
            b.addAction(UIAction { [weak self] _ in
                guard let self, genome.band(axis) != i else { return }
                var next = genome
                next[axis] = [16,50,84][i]
                change(next)
            },for:.touchUpInside)
            func style(selected:Bool) -> UIButton.Configuration {
                var config = UIButton.Configuration.plain().typed
                if #available(iOS 26,*) {
                    config = selected ? .prominentGlass().typed : .glass().typed
                } else if selected {
                    config = .filled().typed
                }
                config.cornerStyle = .fixed
                config.background.cornerRadius = 19
                config.baseBackgroundColor = selected ? .label : nil
                config.baseForegroundColor = selected ? Self.reverseInk : TideTheme.ink.color
                config.image = UIImage(icon:icons[i])
                config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize:18,weight:.medium)
                config.title = name
                config.titleLineBreakMode = .byWordWrapping
                config.titleAlignment = .center
                config.imagePlacement = .top
                config.imagePadding = 7
                config.contentInsets = .init(top:8,leading:1,bottom:8,trailing:1)
                config.titleTextAttributesTransformer = .init { input in
                    var output = input
                    output.font = TideTheme.TypeRole.meta.font
                    return output
                }
                return config
            }
            let idle = style(selected:false), selected = style(selected:true)
            row.addArrangedSubview(b)
            render.append { genome in
                let chosen = genome.band(axis) == i
                guard b.configuration == nil || b.accessibilityTraits.contains(.selected) != chosen else { return }
                b.tintColor = chosen ? .label : TideTheme.ink.color
                b.configuration = chosen ? selected : idle
                b.accessibilityTraits = chosen ? [.button,.selected] : .button
            }
        }
        controls.addArrangedSubview(row)
        controls.setCustomSpacing(14,after:row)
    }

    private func navigate(back:Bool) {
        guard let next = back ? past.popLast() : future.popLast() else { return }
        if back { future.append(genome) } else { past.append(genome) }
        genome = next
        comparing = false
        refreshTraits()
        playTone()
    }
    private func change(_ next:DotGenome) {
        guard next != genome else { return }
        past.append(genome)
        future.removeAll()
        genome = next
        comparing = false
        TouchFeedback.shared.play(.confirm)
        refreshTraits()
        playTone()
    }

    private func randomize() {
        var next = DotGenome()
        for item in locked { for axis in item.axes { next[axis] = genome[axis] } }
        let start = genome
        change(next)
        guard start != next,view.window != nil,!UIAccessibility.isReduceMotionEnabled else { return }
        let item = active
        reveal?.cancel()
        reveal = Task { [weak self] in
            for frame in 1...18 {
                guard !Task.isCancelled,let self,self.genome == next,self.active == item,!self.comparing else { return }
                let t = Double(frame)/18
                var mixed = start
                for axis in DotGenome.keys.indices {
                    let progress = min(1,max(0,(t - Double(axis%3)*0.09)*1.3))
                    let eased = progress*progress*(3-2*progress)
                    mixed[axis] = start[axis] + Int((Double(next[axis]-start[axis])*eased).rounded())
                }
                self.spectrum.show(mixed,item,comparison:nil)
                self.render.forEach { $0(mixed) }
                self.signature.text = mixed.signature
                self.preview(mixed)
                if frame == 9 { TouchFeedback.shared.play(.detent) }
                try? await Task.sleep(for:.milliseconds(30))
            }
            guard let self,!Task.isCancelled else { return }
            self.refreshTraits()
            TouchFeedback.shared.play(.success)
            UIAccessibility.post(notification:.announcement,argument:self.signature.text)
        }
    }

    private func playTone() {
        guard audible,CACurrentMediaTime()-lastSound > 0.11 else { return }
        lastSound = CACurrentMediaTime()
        let genes = DotGenome.keys.indices.map { genome[$0] }
        Task { await chime.play(genes) }
    }
    private func preview(_ shown:DotGenome) {
        switch active {
        case .mind:
            descriptionLine.text = shown.portraitText
        case .feeling:
            descriptionLine.text = [
                L10n.string("dots.personality_studio.i_keep_a_straight_face", table: .dots),
                L10n.string("dots.personality_studio.i_ll_keep_it_warm", table: .dots),
                L10n.string("dots.personality_studio.i_ll_sneak_a_little", table: .dots)
            ][shown.band(3)]
        case .social:
            let topic = [L10n.string("dots.personality_studio.making_things", table: .dots),L10n.string("dots.personality_studio.people_s_stories", table: .dots),L10n.string("dots.personality_studio.science", table: .dots)][shown.band(7)]
            let style = [L10n.string("dots.personality_studio.keep_replies_short", table: .dots),L10n.string("dots.personality_studio.talk_it_through_with_you", table: .dots),L10n.string("dots.personality_studio.go_into_detail", table: .dots)][shown.band(6)]
            descriptionLine.text = L10n.format("dots.personality_studio.i_love_and_tend_to", table: .dots, String(describing: topic), String(describing: style))
        case .autonomy:
            let style = [L10n.string("dots.personality_studio.wait_for_you_to_ask", table: .dots),L10n.string("dots.personality_studio.suggest_a_direction", table: .dots),L10n.string("dots.personality_studio.take_the_lead", table: .dots)][shown.band(4)]
            let route = [L10n.string("dots.personality_studio.stay_on_familiar_ground", table: .dots),L10n.string("dots.personality_studio.weigh_the_alternatives", table: .dots),L10n.string("dots.personality_studio.look_for_new_paths", table: .dots)][shown.band(5)]
            descriptionLine.text = L10n.format("dots.personality_studio.i_ll_and", table: .dots, String(describing: style), String(describing: route))
        case .work:
            descriptionLine.text = [
                L10n.string("dots.personality_studio.i_check_assumptions_before_i", table: .dots),
                L10n.string("dots.personality_studio.i_break_bigger_goals_into", table: .dots),
                L10n.string("dots.personality_studio.i_like_to_make_something", table: .dots)
            ][shown.band(8)]
        }
        example.text = shown.example
        behavior.text = shown.behavior
    }

    private func refreshTraits() {
        reveal?.cancel()
        let shown = comparing ? original : genome
        spectrum.show(shown,active,comparison:comparing ? genome : nil)
        signature.text = comparing ? L10n.string("dots.personality_studio.original", table: .dots)+original.signature : genome.signature
        preview(shown)
        saveControl?.isEnabled = !comparing
        relight(shown)
        controls.isUserInteractionEnabled = !comparing
        controls.accessibilityElementsHidden = comparing
        render.forEach { $0(shown) }
        undo.isEnabled = !past.isEmpty
        redo.isEnabled = !future.isEmpty
        restore.isEnabled = genome != original
        compare.isEnabled = genome != original
        compare.tintColor = comparing ? active.ink : TideTheme.ink.color
        compare.accessibilityLabel = comparing ? L10n.string("accessibility.personality_studio.show_edits", table: .accessibility) : L10n.string("accessibility.personality_studio.compare_original", table: .accessibility)
        shuffle.isEnabled = locked.count < Facet.allCases.count
        // UIToolbar re-applies its items’ enabled states when laying out a group.
        // Keep the source item and the accessible custom button in sync.
        for toolbar in [bottomBar] {
            for item in toolbar.items ?? [] {
                if let control = item.customView as? UIButton, item.isEnabled != control.isEnabled {
                    item.isEnabled = control.isEnabled
                }
            }
        }
        shuffle.tintColor = active.ink
        sound.setImage((audible ? StudioSymbol.sound : .mute).image(),for:.normal)
        sound.accessibilityValue = audible ? L10n.string("accessibility.personality_studio.on", table: .accessibility) : L10n.string("accessibility.personality_studio.off", table: .accessibility)
        let pinned = locked.contains(active)
        let changed = displayedLock != nil && displayedLock != pinned
        displayedLock = pinned
        let lockSymbol = UIImage(icon:pinned ? "lock.fill" : "lock.open")
        let lockInk = pinned ? active.ink : TideTheme.ink.color
        let colors = UIImage.SymbolConfiguration(paletteColors:[active.ink,.label])
        skillMark.image = UIImage(icon:"bubble.left.and.bubble.right.fill",
            withConfiguration:UIImage.SymbolConfiguration(pointSize:22,weight:.medium).applying(colors))
        let icon = latch
        icon.tintColor = lockInk
        lock.accessibilityTraits = pinned ? [.button,.selected] : [.button]
        if changed && !UIAccessibility.isReduceMotionEnabled,let lockSymbol {
            icon.setSymbolImage(lockSymbol,contentTransition:.replace)
        } else { icon.image = lockSymbol }
        if changed && !UIAccessibility.isReduceMotionEnabled {
            let snap = CAKeyframeAnimation(keyPath:"transform")
            snap.values = [CGAffineTransform.identity,
                           CGAffineTransform(translationX:0,y:-2.5).scaledBy(x:0.92,y:1.12),
                           CGAffineTransform(translationX:0,y:1).scaledBy(x:1.1,y:0.85),
                           .identity].map { NSValue(caTransform3D:CATransform3DMakeAffineTransform($0)) }
            snap.keyTimes = [0,0.32,0.54,1]
            snap.duration = 0.32
            icon.layer.add(snap,forKey:"latch")
        }
        lock.accessibilityLabel = pinned ? L10n.string("accessibility.personality_studio.unlock_for_randomization", table: .accessibility) : L10n.string("accessibility.personality_studio.lock_during_randomization", table: .accessibility)
        lock.accessibilityValue = active.name
        facetName.text = active.name
        facetName.textColor = active.ink
    }
    private func finish() {
        reveal?.cancel()
        if let dotID {
            view.isUserInteractionEnabled = false
            isModalInPresentation = true
            signature.text = L10n.string("dots.personality_studio.saving", table: .dots)
            _ = try? DotCheckpointService.shared.createCheckpoint(
                dotId: dotID,
                kind: .preUpdate,
                label: L10n.string("dots.personality_studio.pre_personality_update", table: .dots),
                note: "Personality Studio DNA update"
            )
            Task {
                do {
                    _ = try await api.json("dots/\(dotID)/dna","PATCH",["dna":genome.values])
                    TouchFeedback.shared.play(.success)
                    dismiss(animated:true)
                } catch {
                    view.isUserInteractionEnabled = true
                    isModalInPresentation = false
                    signature.text = genome.signature
                    alert(error.localizedDescription)
                }
            }
        } else if personal {
            _ = try? DotCheckpointService.shared.createCheckpoint(
                dotId: CompanionRuntime.primary,
                kind: .preUpdate,
                label: L10n.string("dots.personality_studio.pre_personality_update", table: .dots),
                note: "Personal Dot Personality DNA update"
            )
            var profile = BotProfile.current
            profile.dna = genome.values
            do {
                try profile.save()
                TouchFeedback.shared.play(.success)
                dismiss(animated:true)
            } catch { alert(error.localizedDescription) }
        } else {
            dismiss(animated:true) { [accept,genome] in accept?(genome) }
        }
    }

}

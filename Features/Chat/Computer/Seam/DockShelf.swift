import UIKit

/// The shelf everything stands on: a thick pane of glass seen from the front and a little from above. It takes the light of what
/// lies behind it, holds the reflections of what stands on it, and ends in a bright edge where the lights of running programs are.
/// At the side of the screen it is seen flat, and put away it closes to a short handle.
final class DockShelf:UIView {
    /// How deep it is, how much narrower its far edge is, where things stand on it from its near edge, and how thick the pane is.
    static let deep:CGFloat = 47, lean:CGFloat = 21, stand:CGFloat = 19, lip:CGFloat = 3
    private final class Shape:UIView { override class var layerClass:AnyClass { CAShapeLayer.self }; var form:CAShapeLayer { layer as! CAShapeLayer } }
    private let blur = UIVisualEffectView(effect:UIBlurEffect(style:.systemUltraThinMaterial)), cut = Shape(), cutMirrors = Shape()
    private let light = CAGradientLayer(), sheen = CAGradientLayer(), far = CAShapeLayer(), near = CAShapeLayer(), face = CAShapeLayer(), under = CALayer(), dashes = CAShapeLayer()
    /// Reflections lie in here, and only in the glass.
    let pool = UIView(); private let hold = UIView()
    private var side = SeamBar.Side.bottom
    var scale:CGFloat = 1

    init() {
        super.init(frame:.zero)
        isUserInteractionEnabled = false
        under.shadowColor = UIColor.black.cgColor; under.shadowOpacity = 0.34; under.shadowRadius = 9; under.shadowOffset = CGSize(width:0,height:7); layer.addSublayer(under)
        addSubview(blur); blur.mask = cut; blur.contentView.layer.addSublayer(light)
        addSubview(hold); hold.addSubview(pool); hold.mask = cutMirrors
        sheen.startPoint = CGPoint(x:0,y:0.2); sheen.endPoint = CGPoint(x:1,y:0.8); sheen.colors = [UIColor(white:1,alpha:0),UIColor(white:1,alpha:0.13),UIColor(white:1,alpha:0.02),UIColor(white:1,alpha:0.09),UIColor(white:1,alpha:0)].map(\.cgColor); sheen.locations = [0.1,0.3,0.42,0.7,0.9]
        hold.layer.addSublayer(sheen)
        for line in [face,far,near,dashes] { layer.addSublayer(line) }
        far.fillColor = nil; far.lineWidth = 1; near.fillColor = nil; near.lineWidth = 1.3; near.lineCap = .round; dashes.fillColor = UIColor(white:1,alpha:0.62).cgColor
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (one:DockShelf,_) in one.dress() }
        dress()
    }
    required init?(coder:NSCoder) { fatalError() }
    private func dress() {
        let night = traitCollection.userInterfaceStyle == .dark, flat = side == .bottom
        light.colors = (flat ? night ? [0.2,0.32,0.56] : [0.28,0.42,0.72] : night ? [0.1,0.08,0.1] : [0.34,0.26,0.34]).map { UIColor(red:0.93,green:0.93,blue:1,alpha:$0).cgColor }
        light.startPoint = flat ? CGPoint(x:0.5,y:0) : CGPoint(x:0,y:0.5); light.endPoint = flat ? CGPoint(x:0.5,y:1) : CGPoint(x:1,y:0.5); light.locations = flat ? [0,0.5,1] : [0,0.5,1]
        far.strokeColor = UIColor(white:1,alpha:night ? 0.34 : 0.62).cgColor; near.strokeColor = UIColor(white:1,alpha:night ? 0.92 : 1).cgColor
        face.fillColor = (night ? UIColor(red:0.42,green:0.43,blue:0.5,alpha:0.92) : UIColor(red:0.62,green:0.63,blue:0.69,alpha:0.95)).cgColor
    }
    /// A shape with round corners through these places.
    static func shape(_ points:[CGPoint],_ round:[CGFloat]) -> CGPath {
        let path = CGMutablePath(), count = points.count, last = points[count - 1], first = points[0]
        path.move(to:CGPoint(x:(last.x + first.x) / 2,y:(last.y + first.y) / 2))
        for n in 0..<count { path.addArc(tangent1End:points[n],tangent2End:points[(n + 1) % count],radius:round[n]) }
        path.closeSubpath(); return path
    }
    /// The four corners in a row of this size, far left first. `gone` closes it to the handle.
    static func corners(_ size:CGSize,_ side:SeamBar.Side,_ scale:CGFloat,_ gone:CGFloat) -> [CGPoint] {
        guard side == .bottom else { return [CGPoint(x:0,y:0),CGPoint(x:size.width,y:0),CGPoint(x:size.width,y:size.height),CGPoint(x:0,y:size.height)] }
        let lean = min(size.width / 4,Self.lean * scale) * (1 - gone), top = max(0,size.height - Self.deep * scale) * (1 - gone), low = size.height - Self.lip * (1 - gone)
        return [CGPoint(x:lean,y:top),CGPoint(x:size.width - lean,y:top),CGPoint(x:size.width,y:low),CGPoint(x:0,y:low)]
    }
    func lay(_ size:CGSize,_ side:SeamBar.Side,_ gone:CGFloat) {
        if side != self.side { self.side = side; dress() }
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        let flat = side == .bottom, all = CGRect(origin:.zero,size:size), at = Self.corners(size,side,scale,gone), end = min(size.width,size.height) / 2
        let big = flat ? 5 + (end - 5) * gone : 16 * scale + (end - 16 * scale) * gone, round:[CGFloat] = flat ? [big,big,4 + (end - 4) * gone,4 + (end - 4) * gone] : [big,big,big,big]
        let path = Self.shape(at,round), box = path.boundingBox
        blur.frame = all; hold.frame = all; pool.bounds.size = size; pool.center = CGPoint(x:size.width / 2,y:size.height / 2)
        cut.frame = all; cut.form.path = path; cutMirrors.frame = all; cutMirrors.form.path = path
        light.frame = box; sheen.frame = box; under.shadowPath = path
        let still = max(0,1 - gone * 2)
        if flat {
            // The far edge catches a little light, the near one all of it. Below it the pane shows how thick it is.
            let line = CGMutablePath(); line.move(to:CGPoint(x:at[0].x + 4,y:at[0].y + 0.5)); line.addLine(to:CGPoint(x:at[1].x - 4,y:at[1].y + 0.5)); far.path = line
            let edge = CGMutablePath(); edge.move(to:CGPoint(x:at[3].x + 3.5,y:at[3].y - 0.4)); edge.addLine(to:CGPoint(x:at[2].x - 3.5,y:at[2].y - 0.4)); near.path = edge
            face.path = CGPath(roundedRect:CGRect(x:at[3].x + 1.2,y:at[3].y - 2,width:max(4,at[2].x - at[3].x - 2.4),height:Self.lip + 2),cornerWidth:2,cornerHeight:2,transform:nil)
        } else { far.path = Self.shape(at,round); near.path = nil; face.path = nil }
        far.opacity = Float(flat ? still : 1); near.opacity = Float(still); face.opacity = Float(still); sheen.opacity = Float(still); hold.alpha = still
    }
    /// The crossing between two kinds of things: short lines that get wider towards the front.
    func cross(_ places:[CGFloat],_ size:CGSize,_ shown:CGFloat) {
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        dashes.opacity = Float(max(0,shown)); guard shown > 0 else { return }
        let path = CGMutablePath(), flat = side == .bottom, top = size.height - Self.deep * scale + 5, low = size.height - Self.lip - 5
        for at in places {
            if flat {
                // Whoever looks from the middle sees a line that runs towards the vanishing point.
                let lean = (at - size.width / 2) / max(1,size.width / 2) * Self.lean * scale
                for n in 0..<6 { let t = CGFloat(n) / 5, y = top + (low - top) * pow(t,1.12), wide = 4 + 3 * t, high = 1.1 + 1.1 * t; path.addRoundedRect(in:CGRect(x:at - lean * (0.6 - t) - wide / 2,y:y - high / 2,width:wide,height:high),cornerWidth:high / 2,cornerHeight:high / 2) }
            } else { for n in 0..<6 { let x = size.width * (0.2 + 0.12 * CGFloat(n)); path.addRoundedRect(in:CGRect(x:x - 2,y:at - 1,width:4,height:2),cornerWidth:1,cornerHeight:1) } }
        }
        dashes.path = path
    }

    // MARK: Reflections and lights

    /// The same picture upside down, getting weaker with every point it is away from the glass.
    static func mirror(_ image:UIImage) -> UIImage {
        let side:CGFloat = 128, form = UIGraphicsImageRendererFormat(); form.scale = 1; form.opaque = false
        return UIGraphicsImageRenderer(size:CGSize(width:side,height:side),format:form).image { context in
            let c = context.cgContext
            c.saveGState(); c.translateBy(x:0,y:side); c.scaleBy(x:1,y:-1); image.draw(in:CGRect(x:0,y:0,width:side,height:side)); c.restoreGState()
            c.setBlendMode(.destinationIn)
            let fade = CGGradient(colorsSpace:CGColorSpaceCreateDeviceGray(),colors:[UIColor(white:0,alpha:0.62).cgColor,UIColor(white:0,alpha:0.26).cgColor,UIColor(white:0,alpha:0).cgColor] as CFArray,locations:[0.05,0.3,0.62])!
            c.drawLinearGradient(fade,start:.zero,end:CGPoint(x:0,y:side),options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        }
    }
    /// A small light in the edge of the glass.
    static let lamp:UIImage = {
        let size = CGSize(width:34,height:16)
        return UIGraphicsImageRenderer(size:size).image { context in
            let c = context.cgContext, space = CGColorSpace(name:CGColorSpace.sRGB)!
            func glow(_ wide:CGFloat,_ high:CGFloat,_ colours:[UIColor]) {
                c.saveGState(); c.translateBy(x:size.width / 2,y:size.height / 2); c.scaleBy(x:wide / 2,y:high / 2)
                c.drawRadialGradient(CGGradient(colorsSpace:space,colors:colours.map(\.cgColor) as CFArray,locations:nil)!,startCenter:.zero,startRadius:0,endCenter:.zero,endRadius:1,options:[]); c.restoreGState()
            }
            glow(34,16,[UIColor(red:0.55,green:0.86,blue:1,alpha:0.75),UIColor(red:0.4,green:0.75,blue:1,alpha:0.22),UIColor(red:0.4,green:0.75,blue:1,alpha:0)])
            glow(15,5.5,[.white,UIColor(red:0.9,green:0.98,blue:1,alpha:0.95),UIColor(red:0.7,green:0.92,blue:1,alpha:0)])
        }
    }()
}

import UIKit

/// Every picture on the keyboard, drawn for it on one 24-point grid with one round line.
/// M L H V C Q Z work as in SVG. `O x y r` is a circle, `R x y w h r` a rounded box and `A x y r from to` an arc in degrees.
enum KeyGlyph:String,CaseIterable {
    case shift, shiftOn, shiftLock, delete, enter, search, right, left, up, down, check, globe, face, hide, clips, mic, hand, undo, close, again, bring, clock, trash, add
    case dot, fix, rewrite, shorter, longer, warm, formal, translate, explain, reply, letters, copy, more, picture, phrases
    case people, nature, food, play, travel, things, flags, signs
    case toneTwo, toneThree, toneFour, toneFive

    private var art:(line:String,fill:String) {
        switch self {
        case .shift: ("M12 4.6 L19.4 12.2 H15.6 V19 H8.4 V12.2 H4.6 Z","")
        case .shiftOn: ("M12 4.6 L19.4 12.2 H15.6 V19 H8.4 V12.2 H4.6 Z","M12 4.6 L19.4 12.2 H15.6 V19 H8.4 V12.2 H4.6 Z")
        case .shiftLock: ("M12 3.6 L19 10.8 H15.4 V15.4 H8.6 V10.8 H5 Z M8.6 19.8 H15.4","M12 3.6 L19 10.8 H15.4 V15.4 H8.6 V10.8 H5 Z")
        case .delete: ("M9.4 5.8 H18 Q20.8 5.8 20.8 8.6 V15.4 Q20.8 18.2 18 18.2 H9.4 Q8.2 18.2 7.4 17.3 L3.2 12 L7.4 6.7 Q8.2 5.8 9.4 5.8 Z M11.8 9.6 L16.6 14.4 M16.6 9.6 L11.8 14.4","")
        case .enter: ("M19.4 5.6 V9.8 Q19.4 13.4 15.8 13.4 H4.8 M9 9.2 L4.8 13.4 L9 17.6","")
        case .search: ("O 10.6 10.6 6.1 M15.2 15.2 L20 20","")
        case .right: ("M4.6 12 H19.2 M13.4 6.2 L19.2 12 L13.4 17.8","")
        case .left: ("M14.4 5.6 L8 12 L14.4 18.4","")
        case .up: ("M12 19.2 V4.8 M6.2 10.6 L12 4.8 L17.8 10.6","")
        case .down: ("M5.6 9.2 L12 15.6 L18.4 9.2","")
        case .check: ("M4.8 12.8 L9.8 17.6 L19.4 6.8","")
        case .globe: ("O 12 12 8.4 M3.6 12 H20.4 M12 3.6 C6.8 8.4 6.8 15.6 12 20.4 C17.2 15.6 17.2 8.4 12 3.6","")
        case .face: ("O 12 12 8.4 M8 13.8 C9.2 17 14.8 17 16 13.8","O 9.2 9.8 1.15 O 14.8 9.8 1.15")
        case .hide: ("R 3.4 4.4 17.2 9.4 2.8 M8.6 10.8 H15.4 M9 17.4 L12 20.4 L15 17.4","O 7.4 7.8 0.95 O 10.5 7.8 0.95 O 13.5 7.8 0.95 O 16.6 7.8 0.95")
        case .clips: ("R 8 3.6 12.2 13.4 3 M4.4 8.6 V16.8 Q4.4 20.6 8.2 20.6 H15.2 M11.6 8.4 H16.6 M11.6 12.2 H14.4","")
        case .mic: ("R 8.9 3 6.2 11.2 3.1 M5.4 11.4 C5.4 19.8 18.6 19.8 18.6 11.4 M12 17.7 V21","")
        case .hand: ("R 3.2 5.8 17.6 12.4 2.8 M14.8 5.8 V18.2 M10.4 9.6 L8 12 L10.4 14.4","")
        case .undo: ("M8.6 4.8 L4.4 9 L8.6 13.2 M4.6 9 H14.2 C21.8 9 21.8 19.4 14.2 19.4 H9.6","")
        case .close: ("M6.4 6.4 L17.6 17.6 M17.6 6.4 L6.4 17.6","")
        case .again: ("A 12 12 7.6 -38 262 M18.4 3.6 V7.6 H14.4","")
        case .bring: ("M7 4.4 H17 Q20.6 4.4 20.6 8 V12.6 Q20.6 16.2 17 16.2 H11.4 L7 20 V16.2 Q3.4 16.2 3.4 12.6 V8 Q3.4 4.4 7 4.4 Z M12 7.2 V13 M9.4 10.6 L12 13.2 L14.6 10.6","")
        case .clock: ("O 12 12 8.4 M12 7 V12.2 L15.6 14.2","")
        case .trash: ("M4.6 6.8 H19.4 M9.2 6.6 V4.2 H14.8 V6.6 M6.6 7 L7.4 18.4 Q7.6 20.4 9.6 20.4 H14.4 Q16.4 20.4 16.6 18.4 L17.4 7","")
        case .add: ("M12 5 V19 M5 12 H19","")
        // A round face of light with a small one beside it: the assistant.
        case .dot: ("A 11 13 7.4 -20 250","M11 8.6 C11.7 11.6 12.4 12.3 15.4 13 C12.4 13.7 11.7 14.4 11 17.4 C10.3 14.4 9.6 13.7 6.6 13 C9.6 12.3 10.3 11.6 11 8.6 Z O 18 5.4 2.1")
        case .fix: ("M3.6 15.4 L7.4 5.4 L11.2 15.4 M5 11.8 H9.8 M12.6 15.6 L15.8 18.8 L21 11.6","")
        case .rewrite: ("M4.8 19.2 L5.8 14.8 L15.8 4.8 L19.2 8.2 L9.2 18.2 Z M13.4 7.2 L16.8 10.6 M13.6 19.4 H19.6","")
        case .shorter: ("M3.8 7 H20.2 M3.8 12 H14.4 M3.8 17 H9.4 M20 13.4 L16.4 17 L20 20.6","")
        case .longer: ("M3.8 7 H9.4 M3.8 12 H14.4 M3.8 17 H20.2 M16.6 3.6 L20.2 7.2 L16.6 10.8","")
        case .warm: ("M12 19.4 C2.4 13.6 3.6 5.4 8.4 5.4 C10.2 5.4 11.4 6.4 12 8 C12.6 6.4 13.8 5.4 15.6 5.4 C20.4 5.4 21.6 13.6 12 19.4 Z","")
        case .formal: ("M8.4 4.4 H15.6 L13.8 8.8 L16.2 16.6 L12 20.6 L7.8 16.6 L10.2 8.8 Z M10.2 8.8 H13.8","")
        case .translate: ("M3.4 6 H13 M8.2 3.8 V6 M11 6 C10.2 10 7.4 12.8 3.6 14.2 M5.2 6.2 C6 9.6 8.4 12 11.6 13.2 M11.6 20.4 L16 10.4 L20.4 20.4 M13.1 17 H18.9","")
        case .explain: ("O 12 12 8.4 M9.6 9.8 C9.6 6.8 14.6 6.8 14.6 9.8 C14.6 11.8 12 11.8 12 13.8","O 12 16.6 1.1")
        case .reply: ("M9.4 5.6 L3.8 10.8 L9.4 16 M4.2 10.8 H13 C18.2 10.8 20.2 13.8 20.2 18.6","")
        case .letters: ("M2.8 17.6 L7.4 6.4 L12 17.6 M4.4 13.8 H10.4 O 17 14.2 3.4 M20.4 10.6 V17.8","")
        case .copy: ("R 8 8 12 12.4 2.8 M4.4 15.4 V6.8 Q4.4 4 7.2 4 H15.4","")
        case .more: ("","O 5.6 12 1.7 O 12 12 1.7 O 18.4 12 1.7")
        case .picture: ("R 3.4 4.6 17.2 14.8 3 M3.8 16.4 L8.6 11.6 L13 16 L15.6 13.4 L20.2 17.6","O 15.4 9 1.6")
        case .phrases: ("M4.4 5.4 H19.6 M4.4 10 H19.6 M4.4 14.6 H12.4 M17 13.4 V20 M13.7 16.7 H20.3","")
        case .people: ("O 12 8.2 3.9 M4.6 20 C5.4 12.2 18.6 12.2 19.4 20","")
        case .nature: ("M5 19 C3.4 9 10 4.4 19.6 4.4 C19.6 14 15 20.6 5 19 Z M5 19 L13.4 10.6","")
        case .food: ("M5 8.4 H16.6 V14.2 Q16.6 19 11.8 19 H9.8 Q5 19 5 14.2 Z M16.6 9.8 H17.4 C21.6 9.8 21.6 15 17.4 15 H16.6 M8.8 3.4 V5.4 M12.8 3.4 V5.4","")
        case .play: ("O 12 12 8.4 M12 3.6 V20.4 M5.8 6.4 C9.4 9.4 9.4 14.6 5.8 17.6 M18.2 6.4 C14.6 9.4 14.6 14.6 18.2 17.6","")
        case .travel: ("M4 16.6 V12.4 L6.2 7.4 Q6.8 6 8.4 6 H15.6 Q17.2 6 17.8 7.4 L20 12.4 V16.6 Z M4 12.4 H20 M6.8 16.8 V18.8 M17.2 16.8 V18.8","")
        case .things: ("M9.2 17 C9.2 14.4 6 13.4 6 9.6 C6 1.6 18 1.6 18 9.6 C18 13.4 14.8 14.4 14.8 17 Z M10.2 20.4 H13.8","")
        case .flags: ("M6 21 V4 C10 2.4 13 6.6 18.6 4.6 V13 C13 15 10 10.8 6 12.4","")
        case .signs: ("M12 19.8 C1 13 2.4 4.6 7.8 4.6 C9.8 4.6 11.2 5.6 12 7.4 C12.8 5.6 14.2 4.6 16.2 4.6 C21.6 4.6 23 13 12 19.8 Z","")
        case .toneTwo: ("M7.6 15.8 L16.4 8.2","")
        case .toneThree: ("M6.8 8.8 L12 15 L17.2 8.8","")
        case .toneFour: ("M7.6 8.2 L16.4 15.8","")
        case .toneFive: ("","O 12 12 1.9")
        }
    }
    static func tone(_ text:String) -> KeyGlyph? { ["ˊ":.toneTwo,"ˇ":.toneThree,"ˋ":.toneFour,"˙":.toneFive][text] }

    private static var made:[String:UIImage] = [:]
    /// Drawn once for each size and kept. It is a template, so it takes the colour of the view.
    @MainActor func image(_ size:CGFloat = 23,weight:CGFloat = 1.75) -> UIImage {
        let key = "\(rawValue) \(size) \(weight)"
        if let known = Self.made[key] { return known }
        let art = art, unit = size / 24
        let image = UIGraphicsImageRenderer(size:CGSize(width:size,height:size)).image { context in
            context.cgContext.scaleBy(x:unit,y:unit)
            UIColor.black.set()
            if !art.fill.isEmpty { Self.path(art.fill).fill() }
            let line = Self.path(art.line)
            // The line keeps its weight on screen while the drawing grows, as letters do.
            line.lineWidth = weight / unit * (size / 23)
            line.lineCapStyle = .round
            line.lineJoinStyle = .round
            line.stroke()
        }.withRenderingMode(.alwaysTemplate)
        Self.made[key] = image
        return image
    }
    static func path(_ text:String) -> UIBezierPath {
        let path = UIBezierPath()
        let parts = text.split(separator:" ").flatMap { part -> [Substring] in
            guard let first = part.first, first.isLetter, part.count > 1 else { return [part] }
            return [part.prefix(1),part.dropFirst()]
        }
        var at = 0, order = "M"
        func take(_ count:Int) -> [CGFloat] { defer { at += count }; return parts[at..<min(parts.count,at + count)].map { CGFloat(Double($0) ?? 0) } }
        while at < parts.count {
            if parts[at].first!.isLetter { order = String(parts[at]); at += 1; if order == "Z" { path.close(); continue } }
            let here = path.isEmpty ? .zero : path.currentPoint
            switch order {
            case "M": let n = take(2); path.move(to:CGPoint(x:n[0],y:n[1]))
            case "L": let n = take(2); path.addLine(to:CGPoint(x:n[0],y:n[1]))
            case "H": path.addLine(to:CGPoint(x:take(1)[0],y:here.y))
            case "V": path.addLine(to:CGPoint(x:here.x,y:take(1)[0]))
            case "Q": let n = take(4); path.addQuadCurve(to:CGPoint(x:n[2],y:n[3]),controlPoint:CGPoint(x:n[0],y:n[1]))
            case "C": let n = take(6); path.addCurve(to:CGPoint(x:n[4],y:n[5]),controlPoint1:CGPoint(x:n[0],y:n[1]),controlPoint2:CGPoint(x:n[2],y:n[3]))
            case "O": let n = take(3); path.move(to:CGPoint(x:n[0] + n[2],y:n[1])); path.addArc(withCenter:CGPoint(x:n[0],y:n[1]),radius:n[2],startAngle:0,endAngle:.pi * 2,clockwise:true); path.close()
            case "R": let n = take(5); path.append(UIBezierPath(roundedRect:CGRect(x:n[0],y:n[1],width:n[2],height:n[3]),cornerRadius:n[4]))
            case "A":
                let n = take(5), from = n[3] * .pi / 180
                path.move(to:CGPoint(x:n[0] + n[2] * cos(from),y:n[1] + n[2] * sin(from)))
                path.addArc(withCenter:CGPoint(x:n[0],y:n[1]),radius:n[2],startAngle:from,endAngle:n[4] * .pi / 180,clockwise:true)
            default: at += 1
            }
        }
        return path
    }
}

extension UIButton {
    /// A plain button that shows one of the keyboard's own pictures.
    static func pictured(_ glyph:KeyGlyph,_ name:String,id:String,size:CGFloat = 23,_ act:@escaping ()->Void) -> UIButton {
        let button = KeyTapButton(frame:.zero)
        button.setImage(glyph.image(size),for:.normal)
        button.accessibilityLabel = KeyWords.say(name)
        button.accessibilityIdentifier = id
        button.tintColor = KeyInk.quiet
        button.addAction(UIAction { _ in act() },for:.touchUpInside)
        return button
    }
}
extension UIButton {
    /// A quiet word that does something.
    static func worded(_ title:String,name:String? = nil,id:String,_ act:@escaping ()->Void) -> UIButton {
        let button = KeyTapButton(frame:.zero)
        if !title.isEmpty { button.setTitle(KeyWords.say(title),for:.normal) }
        button.titleLabel?.font = .systemFont(ofSize:16)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.7
        button.setTitleColor(KeyInk.quiet,for:.normal)
        button.accessibilityLabel = KeyWords.say(name ?? title)
        button.accessibilityIdentifier = id
        button.addAction(UIAction { _ in act() },for:.touchUpInside)
        return button
    }
    /// The width its word needs.
    var worth:CGFloat { ceil((title(for:.normal).map { ($0 as NSString).size(withAttributes:[.font:titleLabel?.font ?? .systemFont(ofSize:16)]).width } ?? 0)) }
}
/// Gives way under the finger and comes back.
final class KeyTapButton:UIButton {
    override var isHighlighted:Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            alpha = isHighlighted ? 0.55 : 1
            KeyMotion.spring(isHighlighted ? 0.12 : 0.38,isHighlighted ? 0 : 0.34) { self.imageView?.transform = self.isHighlighted ? CGAffineTransform(scaleX:0.84,y:0.84) : .identity }
        }
    }
}

/// The keyboard's movement in one place. Every change starts from what is on screen, so it can be stopped, turned round and
/// followed by the next one.
@MainActor enum KeyMotion {
    static var still:Bool { UIAccessibility.isReduceMotionEnabled }
    static func spring(_ duration:Double,_ bounce:Double = 0.12,speed:CGFloat = 0,_ change:@escaping ()->Void,done:((Bool)->Void)? = nil) {
        if still { UIView.animate(withDuration:0.16,delay:0,options:[.beginFromCurrentState,.allowUserInteraction],animations:change,completion:done); return }
        UIView.animate(springDuration:duration,bounce:bounce,initialSpringVelocity:speed,delay:0,options:[.beginFromCurrentState,.allowUserInteraction],animations:change,completion:done)
    }
    static func fade(_ duration:Double = 0.16,_ change:@escaping ()->Void,done:((Bool)->Void)? = nil) {
        UIView.animate(withDuration:duration,delay:0,options:[.beginFromCurrentState,.allowUserInteraction,.curveEaseOut],animations:change,completion:done)
    }
}

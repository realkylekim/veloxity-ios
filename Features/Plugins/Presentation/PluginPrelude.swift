import UIKit

/// A plate drawn for each desk at the size of its actual sheet. Instructions
/// entered using an example remain editable and never start a task by themselves.
final class PluginPrelude:UIStackView {
    init(_ kind:String, title:UILabel, detail:UILabel? = nil) {
        super.init(frame:.zero)
        axis = .vertical
        spacing = 7
        let art = PluginPlate(kind)
        addArrangedSubview(art)
        let height = art.heightAnchor.constraint(equalToConstant:kind == "image" ? 174 : 124)
        height.priority = .init(999)
        height.isActive = true
        setCustomSpacing(16,after:art)
        title.numberOfLines = 0
        title.font = TideTheme.serif(29,.regular,.title1)
        title.adjustsFontForContentSizeCategory = true
        title.accessibilityTraits.insert(.header)
        title.textColor = TideTheme.ink.color
        title.textAlignment = .natural
        addArrangedSubview(title)
        if let detail {
            detail.textAlignment = .natural
            detail.textColor = TideTheme.secondary.color
            addArrangedSubview(detail)
        }
        accessibilityIdentifier = "plugin." + kind + ".intro"
    }
    required init(coder:NSCoder) { fatalError() }
}

final class PluginExamples:UIStackView {
    init(_ kind:String, field:UITextView) {
        super.init(frame:.zero)
        axis = .vertical
        spacing = 2
        for number in 1...2 {
            let key = "plugin.sample." + kind + String(number)
            let example = L10n.string(key,table:.common)
            var style = UIButton.Configuration.plain().typed
            style.title = example
            style.image = UIImage(icon:"arrow.up.right",withConfiguration:UIImage.SymbolConfiguration(pointSize:14,weight:.medium))
            style.imagePadding = 12
            style.imagePlacement = .leading
            style.baseForegroundColor = TideTheme.secondary.color
            style.titleAlignment = .leading
            style.contentInsets = .init(top:9,leading:0,bottom:9,trailing:0)
            style.titleTextAttributesTransformer = .init { incoming in
                var updated = incoming
                updated.font = .face(forTextStyle:.subheadline)
                return updated
            }
            let button = UIButton(configuration:style,primaryAction:UIAction { [weak field] _ in
                guard let field, field.isEditable else { return }
                let spacer = field.text.isEmpty || field.text.hasSuffix("\n") ? "" : "\n"
                field.becomeFirstResponder()
                field.selectedRange = NSRange(location:field.text.utf16.count,length:0)
                field.insertText(spacer + example)
            })
            button.contentHorizontalAlignment = .leading
            button.titleLabel?.numberOfLines = 0
            button.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
            button.accessibilityIdentifier = key
            addArrangedSubview(button)
        }
    }
    required init(coder:NSCoder) { fatalError() }
}

/// Vector illustrations use only local artwork and scale without bitmap assets.
private final class PluginPlate:UIView {
    let kind:String
    init(_ kind:String) {
        self.kind = kind
        super.init(frame:.zero)
        isOpaque = false
        contentMode = .redraw
        isAccessibilityElement = false
        layer.cornerCurve = .continuous
        layer.cornerRadius = 24
        clipsToBounds = true
    }
    required init?(coder:NSCoder) { fatalError() }
    override func draw(_ rect:CGRect) {
        guard let g = UIGraphicsGetCurrentContext(), bounds.width > 0 else { return }
        let ink = UIColor(white:0.99,alpha:1)
        let gold = UIColor(red:1,green:0.78,blue:0.49,alpha:1)
        let hot = UIColor(red:0.91,green:0.39,blue:0.21,alpha:1)
        func fill(_ color:UIColor) { color.setFill(); g.fill(bounds) }
        func oval(_ x:CGFloat,_ y:CGFloat,_ rx:CGFloat,_ ry:CGFloat,_ color:UIColor,_ width:CGFloat = 0) {
            let box = CGRect(x:x-rx,y:y-ry,width:rx*2,height:ry*2)
            if width == 0 { color.setFill(); g.fillEllipse(in:box) }
            else { color.setStroke(); g.setLineWidth(width); g.strokeEllipse(in:box) }
        }
        func line(_ a:CGPoint,_ b:CGPoint,_ color:UIColor,_ weight:CGFloat = 1) {
            color.setStroke(); g.setLineWidth(weight); g.move(to:a); g.addLine(to:b); g.strokePath()
        }
        let w = bounds.width, h = bounds.height
        g.setLineCap(.round)
        switch kind {
        case "image":
            // A sunlit print built from overlapping cut-paper silhouettes.
            fill(UIColor(red:0.99,green:0.78,blue:0.55,alpha:1))
            oval(w * 0.68,h * 0.43,h * 0.30,h * 0.30,UIColor(red:1,green:0.95,blue:0.79,alpha:1))
            let hills:[UIColor] = [hot,UIColor(red:0.64,green:0.26,blue:0.17,alpha:1),
                                    UIColor(red:0.28,green:0.22,blue:0.21,alpha:1),UIColor(red:0.12,green:0.17,blue:0.19,alpha:1)]
            for (index,color) in hills.enumerated() {
                let phase = CGFloat(index) * 2.12
                let path = UIBezierPath()
                path.move(to:CGPoint(x:0,y:h))
                for i in 0...120 {
                    let t = CGFloat(i)/120
                    let y = 0.43 + 0.16 * CGFloat(index) + 0.14 * sin(t*5 + phase) + 0.043 * cos(t*17 - phase)
                    path.addLine(to:CGPoint(x:w*t,y:h*y))
                }
                path.addLine(to:CGPoint(x:w,y:h)); path.close()
                color.setFill(); path.fill()
            }
            for i in 0..<3 {
                let x = w * 0.23 + CGFloat(i)*19, y = h*0.24 - CGFloat(i%2)*9
                line(CGPoint(x:x-6,y:y-3),CGPoint(x:x,y:y),hills[2],1.4)
                line(CGPoint(x:x,y:y),CGPoint(x:x+6,y:y-3),hills[2],1.4)
            }
        case "research":
            fill(UIColor(red:0.12,green:0.13,blue:0.23,alpha:1))
            for n in 0..<74 { oval(CGFloat(n*193%757)/757*w,CGFloat(n*67%127),0.9,0.9,ink.withAlphaComponent(0.36)) }
            g.translateBy(x:w/2,y:h/2)
            for i in 0..<6 {
                g.saveGState()
                g.rotate(by:CGFloat(i-3) * 0.21)
                let r = w * 0.37
                oval(0,0,r,25,ink.withAlphaComponent(0.42),0.8)
                let a = CGFloat(i) * 2.24
                oval(cos(a)*r,sin(a)*25,3.8,3.8,i%2 == 0 ? gold : ink)
                g.restoreGState()
            }
            oval(0,0,18,18,hot); oval(-4,-4,10,10,gold)
        case "study":
            fill(UIColor(red:0.19,green:0.29,blue:0.25,alpha:1))
            g.translateBy(x:w/2,y:h*0.79)
            for side in [CGFloat(-1),CGFloat(1)] {
                g.saveGState(); g.scaleBy(x:side,y:1)
                for i in 0...9 {
                    let t = CGFloat(i)/9
                    let r = min(132,w*0.36) - t*48
                    let top = CGFloat(-60) - t*34
                    let path = UIBezierPath()
                    path.move(to:.zero)
                    path.addQuadCurve(to:CGPoint(x:r,y:-5 - t*26),controlPoint:CGPoint(x:r/2,y:-16-t*24))
                    path.addLine(to:CGPoint(x:r,y:top))
                    path.addQuadCurve(to:CGPoint(x:0,y:-54),controlPoint:CGPoint(x:r/2,y:top-10))
                    path.close()
                    (i == 0 ? hot : gold.withAlphaComponent(0.64)).setFill(); path.fill()
                    UIColor(white:0.14,alpha:0.56).setStroke(); path.lineWidth = 0.8; path.stroke()
                }
                g.restoreGState()
            }
            line(CGPoint(x:0,y:-50),CGPoint(x:0,y:8),hot,4)
        case "skills":
            fill(UIColor(red:0.24,green:0.17,blue:0.15,alpha:1))
            g.translateBy(x:w*0.5,y:h*0.5)
            for n in 0..<10 {
                g.rotate(by:.pi/5)
                let path = UIBezierPath(roundedRect:CGRect(x:-5,y:-45,width:10,height:28),cornerRadius:5)
                (n.isMultiple(of:2) ? gold : hot).setFill(); path.fill()
            }
            for x in [-w*0.28,w*0.28] {
                oval(x,0,24,24,ink.withAlphaComponent(0.65),1.6)
                line(CGPoint(x:x-9,y:0),CGPoint(x:x+9,y:0),ink,2)
                line(CGPoint(x:x,y:-9),CGPoint(x:x,y:9),ink,2)
            }
        default:
            fill(UIColor(red:0.12,green:0.23,blue:0.30,alpha:1))
            g.translateBy(x:w/2,y:h/2-3)
            for i in -6...6 {
                let x = CGFloat(i) * 21
                line(CGPoint(x:x,y:-65),CGPoint(x:x,y:65),ink.withAlphaComponent(0.11))
            }
            g.rotate(by:-0.33)
            for r in [15,29,39] as [CGFloat] { oval(0,0,r,39,ink.withAlphaComponent(0.72),1) }
            for y in [-26,-13,0,13,26] as [CGFloat] {
                let x = sqrt(39*39 - y*y)
                line(CGPoint(x:-x,y:y),CGPoint(x:x,y:y),ink.withAlphaComponent(0.72))
            }
            oval(15,-10,9,9,hot)
            oval(15,-10,4,4,ink)
            oval(0,0,45,45,gold,4)
            line(CGPoint(x:27,y:37),CGPoint(x:47,y:64),gold,9)
        }
    }
}

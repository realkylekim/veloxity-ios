import UIKit

/// Measure the actual pane after system occlusions, not the display or a model name.
struct WorkspaceSpacing:Equatable {
    let composer,grid,controls,reading,top,bottom:CGFloat
    init(width:CGFloat,adaptive:Bool) {
        let scale = adaptive ? min(1,max(0,(width - 300) / 480)) : 0
        let edge = adaptive ? 6 + (scale * 18).rounded() : 0
        composer = 12 + edge
        grid = max(TideTheme.margin + edge, (width - 980) / 2)
        controls = 20 + edge
        reading = edge
        top = adaptive ? 12 + (scale * 10).rounded() : 0
        bottom = adaptive ? 14 + (scale * 10).rounded() : 0
    }
}

extension UIViewController {
    var workspaceSpacing:WorkspaceSpacing {
        var owner:UIViewController? = self
        while let controller = owner {
            if let home = controller as? HomeController,home.onNativeTab != nil { break }
            owner = controller.parent
        }
        return WorkspaceSpacing(width:view.safeAreaLayoutGuide.layoutFrame.width,
                                adaptive:traitCollection.userInterfaceIdiom == .pad || owner != nil)
    }
    func finishDetail(_ completion:(()->Void)? = nil) {
        if let home = parent as? HomeController {
            home.closeDetail()
            completion?()
        } else { dismiss(animated:true,completion:completion) }
    }
}

@MainActor enum StarterGlyph {
    /// Shared optical centre and 24-point advance keep the text column fixed.
    static func image(_ name:String) -> UIImage {
        UIGraphicsImageRenderer(size:.init(width:24,height:24)).image { context in
            let c = context.cgContext
            c.setLineWidth(1.65)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            func line(_ points:CGPoint...) { c.addLines(between:points); c.strokePath() }
            func dot(_ x:CGFloat,_ y:CGFloat) { c.fillEllipse(in:CGRect(x:x-1.5,y:y-1.5,width:3,height:3)) }
            switch name {
            case "square.and.pencil":
                let nib = UIBezierPath()
                nib.move(to:.init(x:4,y:18))
                nib.addLine(to:.init(x:6,y:11))
                nib.addLine(to:.init(x:15,y:2))
                nib.addQuadCurve(to:.init(x:21,y:8),controlPoint:.init(x:22,y:1))
                nib.addLine(to:.init(x:12,y:16))
                nib.close()
                c.addPath(nib.cgPath); c.strokePath()
                line(.init(x:6,y:11),.init(x:12,y:16))
                line(.init(x:4,y:21),.init(x:20,y:21))
            case "lightbulb":
                c.translateBy(x:12,y:12)
                c.rotate(by:-0.65)
                c.strokeEllipse(in:.init(x:-11,y:-4.5,width:22,height:9))
                c.rotate(by:1.30)
                c.strokeEllipse(in:.init(x:-11,y:-4.5,width:22,height:9))
                dot(0,0)
            default:
                line(.init(x:4,y:6),.init(x:6,y:8),.init(x:10,y:3))
                line(.init(x:13,y:6),.init(x:20,y:6))
                let path = UIBezierPath(roundedRect:.init(x:4,y:13,width:6,height:6),cornerRadius:2)
                c.addPath(path.cgPath); c.strokePath()
                line(.init(x:13,y:16),.init(x:20,y:16))
            }
        }.withRenderingMode(.alwaysTemplate)
    }
}

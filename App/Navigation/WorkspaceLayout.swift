import UIKit

/// Measure the actual pane after system occlusions, not the display or a model name.
struct WorkspaceSpacing:Equatable {
    let composer,grid,controls,reading,top,bottom:CGFloat
    /// `window` sets the vertical metrics and the corner buttons. They must not move when a column
    /// opens or closes beside this page.
    init(width:CGFloat,adaptive:Bool,window:CGFloat? = nil) {
        let scale = adaptive ? min(1,max(0,(width - 300) / 480)) : 0
        let edge = adaptive ? 6 + (scale * 18).rounded() : 0
        composer = 12 + edge
        grid = max(TideTheme.margin + edge, (width - 980) / 2)
        reading = edge
        let tall = adaptive ? min(1,max(0,((window ?? width) - 300) / 480)) : 0
        // The corner buttons hold their place too, so they follow the window.
        controls = 20 + (adaptive ? 6 + (tall * 18).rounded() : 0)
        top = adaptive ? 12 + (tall * 10).rounded() : 0
        bottom = adaptive ? 14 + (tall * 10).rounded() : 0
    }
}

extension WorkspaceSpacing {
    /// The resting composer runs a little wider than the page above it.
    var dock:CGFloat { grid == TideTheme.margin ? 16 : grid }
    static let popup = WorkspaceSpacing(composer:12,grid:16,controls:14,reading:0,top:14,bottom:8)
    private init(composer:CGFloat,grid:CGFloat,controls:CGFloat,reading:CGFloat,top:CGFloat,bottom:CGFloat) {
        self.composer = composer; self.grid = grid; self.controls = controls
        self.reading = reading; self.top = top; self.bottom = bottom
    }
}

extension UIViewController {
    var workspaceSpacing:WorkspaceSpacing {
        if isPopup { return .popup }
        var owner:UIViewController? = self
        while let controller = owner {
            if let home = controller as? HomeController,home.onNativeTab != nil { break }
            owner = controller.parent
        }
        return WorkspaceSpacing(width:view.safeAreaLayoutGuide.layoutFrame.width,
                                adaptive:traitCollection.userInterfaceIdiom == .pad || owner != nil,
                                window:view.window?.bounds.width)
    }
    func finishDetail(_ completion:(()->Void)? = nil) {
        if let home = parent as? HomeController {
            home.popDetail(completion)
        } else { dismiss(animated:true,completion:completion) }
    }
}

import UIKit

/// A card over the whole workspace. A wide window centres it and dims the rest;
/// a narrow one shows the system sheet, and a fold can move between the two.
final class PopupController:UIViewController,UIAdaptivePresentationControllerDelegate {
    static let size = CGSize(width:572,height:660)
    let content:UIViewController
    private let shade = UIView()
    /// Runs once the card has gone, however it was closed.
    var closed:(()->Void)?
    private var finished = false

    init(_ content:UIViewController) {
        self.content = content
        super.init(nibName:nil,bundle:nil)
        modalPresentationStyle = .formSheet
        preferredContentSize = Self.size
        presentationController?.delegate = self
        if let sheet = sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = false
        }
        shade.backgroundColor = UIColor { UIColor.black.withAlphaComponent($0.userInterfaceStyle == .dark ? 0.58 : 0.16) }
        shade.isUserInteractionEnabled = false
        shade.alpha = 0
    }
    required init?(coder:NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TideTheme.paper.color
        addChild(content)
        view.install(content.view)
        content.view.pinEdges(to:view)
        content.didMove(toParent:self)
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (card:PopupController,_:UITraitCollection) in card.placeShade() }
    }
    // The system dims gently. The reference design turns the workspace down.
    private func placeShade() {
        guard let container = presentationController?.containerView else { return }
        shade.isHidden = container.traitCollection.horizontalSizeClass == .compact
        sheetPresentationController?.preferredCornerRadius = shade.isHidden ? nil : 30
        guard shade.superview !== container else { return }
        shade.frame = container.bounds
        shade.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        container.insertSubview(shade,at:0)
    }
    override func viewIsAppearing(_ animated:Bool) {
        super.viewIsAppearing(animated)
        placeShade()
        fade(to:1)
    }
    override func viewWillDisappear(_ animated:Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed { fade(to:0) }
    }
    override func viewDidDisappear(_ animated:Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed, !finished else { return }
        finished = true
        shade.removeFromSuperview()
        closed?()
    }
    private func fade(to alpha:CGFloat) {
        guard let transitionCoordinator else { shade.alpha = alpha; return }
        transitionCoordinator.animate(alongsideTransition:{ _ in self.shade.alpha = alpha })
    }
}

extension UIViewController {
    /// Whether this page fills a pop-up card instead of a column or a screen.
    var isPopup:Bool { parent is PopupController }

    /// Leaves its container ready for any other. A page that was pinned into a
    /// card ignores the frame a full-screen presentation gives it and would
    /// open with no size at all, which shows as a black screen.
    func leaveContainer() {
        willMove(toParent:nil)
        view.removeFromSuperview()
        removeFromParent()
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = [.flexibleWidth,.flexibleHeight]
    }
}

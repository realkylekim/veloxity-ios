import UIKit
import SwiftUI

/// UIKit host controller for the Dot Journal editorial surface, used from
/// NativeWorkspace, DotActivityController, and DotStudioController.
final class DotJournalViewController: UIHostingController<DotJournalRootView> {
    init(
        subject: DotJournalSubject,
        pipeline: DotJournalPipeline = .shared,
        api: ChatAPI = ChatAPI(),
        navigator: DotJournalNavigator = DotJournalNavigator(),
        presentsCloseButton: Bool = true
    ) {
        let viewModel = DotJournalViewModel(
            subject: subject,
            pipeline: pipeline,
            api: api,
            navigator: navigator
        )
        weak var weakSelf: DotJournalViewController?
        let closeAction: (() -> Void)? = presentsCloseButton ? {
            weakSelf?.dismiss(animated: true)
        } : nil
        super.init(rootView: DotJournalRootView(model: viewModel, onClose: closeAction))
        weakSelf = self
        view.backgroundColor = TideTheme.paper.color
        title = L10n.format("dots.dot_journal_view.s_journal", table: .dots, String(describing: subject.name))
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

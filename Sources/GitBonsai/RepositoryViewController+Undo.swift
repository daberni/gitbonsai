import Foundation
import GitBonsaiCore

/// How undoing ended, reported in the repository tab.
extension RepositoryViewController: UndoHistoryDelegate {
    func undoHistoryDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.undo.failed", defaultValue: "Not undone", bundle: .module))
    }
}

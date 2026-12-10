import Foundation
import GitEngine

extension OperationProgress.Kind {
    /// The toast that says what stopped: "Rebase stopped on conflicts in 2 files".
    func conflictTitle(count: Int) -> LocalizedStringResource {
        switch self {
        case .rebase: LocalizedStringResource("failure.rebase.conflicts", defaultValue: "Rebase stopped on conflicts in \(count) files", bundle: .module)
        case .merge: LocalizedStringResource("failure.merge.conflicts", defaultValue: "Merge stopped on conflicts in \(count) files", bundle: .module)
        case .cherryPick: LocalizedStringResource("failure.cherryPick.conflicts", defaultValue: "Cherry-pick stopped on conflicts in \(count) files", bundle: .module)
        case .revert: LocalizedStringResource("failure.revert.conflicts", defaultValue: "Revert stopped on conflicts in \(count) files", bundle: .module)
        }
    }
}

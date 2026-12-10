import Foundation
import GitBonsaiCore
import GitEngine

extension RepositoryViewController: ChangesLeftInStashReporting {
    /// An action went through, but the local changes it set aside stay in a stash: conflicts are a toast and show in the working directory, changes git could not bring back at all a report with its output.
    func changesLeftInStash(_ left: ChangesLeftInStash) {
        guard let error = left.restoreError else {
            return reportConflicts(LocalizedStringResource("failure.carried.conflicts", defaultValue: "Local changes came back with conflicts in \(left.conflictedPaths.count) files; the stash “\(left.stash)” stays", bundle: .module), in: left.worktree)
        }
        let summary = LocalizedStringResource("failure.carried.notRestored", defaultValue: "The changes stay in the stash “\(left.stash)”.", bundle: .module)
        prompter.showSheet(title: LocalizedStringResource("failure.stash.notRestored", defaultValue: "Local changes not restored", bundle: .module), summary: summary, details: (error as? GitError)?.details ?? error.localizedDescription)
    }
}

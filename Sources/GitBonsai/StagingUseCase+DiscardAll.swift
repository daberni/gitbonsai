import Foundation
import GitEngine

extension StagingUseCase {
    /// What "Discard all" takes back: everything from the working directory's title and the history row, the unstaged changes from the Unstaged header and the command bar.
    enum DiscardScope {
        case everything, unstaged
    }

    /// Asks first, with a checkbox that adds the untracked files; those go to the Trash, not away for good, since git cannot bring them back.
    /// Conflicted files are left out of the unstaged scope; the whole scope puts them back to HEAD too, while the operation stays in progress.
    func discardAll(_ scope: DiscardScope) {
        guard let status = viewModel.status else { return }
        let tracked = status.entries.filter { !$0.isUntracked && !$0.isIgnored }
        let unstaged = tracked.filter { $0.conflict == nil && $0.worktreeState != .unmodified }.map(\.path)
        let count = scope == .everything ? tracked.count : unstaged.count
        let untracked = status.entries.filter(\.isUntracked).map(\.path)
        guard count > 0 || !untracked.isEmpty else { return }
        let title = scope == .everything ? LocalizedStringResource("files.discardAll.title", defaultValue: "Discard all Changes?", bundle: .module) : LocalizedStringResource("files.discardUnstaged.title", defaultValue: "Discard all unstaged Changes?", bundle: .module)
        let info = scope == .everything ? LocalizedStringResource("files.discardAll.info", defaultValue: "Staged and unstaged changes to \(count) files are lost.", bundle: .module) : LocalizedStringResource("files.discardUnstaged.info", defaultValue: "Unstaged changes to \(count) files are lost; staged changes stay.", bundle: .module)
        let includeUntracked = untracked.isEmpty ? nil : Confirmation<Bool>.Option(title: String(localized: "files.discardAll.includeUntracked", defaultValue: "Also move \(untracked.count) untracked files to the Trash", bundle: .module), isChecked: count == 0)
        let discard = Confirmation.Button(title: String(localized: "common.discard", defaultValue: "Discard", bundle: .module), choice: true, isDestructive: true)
        let question = Confirmation(title: title, info: info, buttons: [discard, .cancel], returnKey: .cancel, option: includeUntracked)
        let root = URL(fileURLWithPath: viewModel.worktree.path.string)
        let prompter = prompter
        Task { [weak self] in
            let answer = await prompter.confirm(question)
            guard answer.isConfirmed, let self else { return }
            let trash = answer.isOptionChecked ? untracked.map { root.appendingPathComponent($0) } : []
            let note = scope == .everything ? "git restore --source=HEAD --staged --worktree -- :/" : "git restore --worktree -- …"
            runner.run(failure: LocalizedStringResource("failure.files.notDiscarded", defaultValue: "Changes not discarded", bundle: .module), note: note, then: { [weak self] in self?.onChange?() }) { worktree in
                if scope == .everything, count > 0 {
                    try await worktree.discardAllChanges()
                } else {
                    try await worktree.discardUnstagedChanges(unstaged)
                }
                for file in trash { try FileManager.default.trashItem(at: file, resultingItemURL: nil) }
            }
        }
    }
}

import System
import AppKit
import GitEngine

extension ActionRunner {
    /// Deletes a local branch without asking, undoable from the status line; when git refuses it as unmerged, asks before deleting it anyway.
    func deleteBranch(_ name: Ref) async {
        let question = ForceQuestion(title: LocalizedStringResource("branch.deleteUnmerged.title", defaultValue: "Delete Branch?", bundle: .module), names: RefString(marked: name.pill.marked), info: LocalizedStringResource("branch.deleteUnmerged.info", defaultValue: "The branch has unmerged changes.", bundle: .module), button: LocalizedStringResource("branch.deleteUnmerged.confirm", defaultValue: "Delete anyway", bundle: .module))
        await performOrForce(failure: LocalizedStringResource("failure.branch.notDeleted", defaultValue: "Branch not deleted", bundle: .module), note: "git branch -d", forcedNote: "git branch -D", undo: .branch(name), refusedBecause: .unmergedBranch, question: question) { try await $0.repository.deleteBranch(name, force: $1) }
    }

    /// Removes a worktree; when git refuses it for modified or untracked files, offers to remove it anyway. True when it is gone.
    func removeWorktree(at path: FilePath) async -> Bool {
        let question = ForceQuestion(title: LocalizedStringResource("worktree.removeDirty.title", defaultValue: "Remove Worktree with Changes?", bundle: .module), names: RefString(marked: Pill.worktree(path.name).marked), button: LocalizedStringResource("worktree.removeDirty.confirm", defaultValue: "Remove anyway", bundle: .module))
        return await performOrForce(failure: LocalizedStringResource("failure.worktree.notRemoved", defaultValue: "Worktree not removed", bundle: .module), note: "git worktree remove", forcedNote: "git worktree remove --force", refusedBecause: .dirtyWorktree, question: question) { try await $0.repository.removeWorktree(at: path, force: $1) }
    }
}


import Foundation
import GitBonsaiCore
import GitEngine

extension RepositoryViewController: MergeDelegate, RenameBranchDelegate, SetBranchUpstreamDelegate, DeleteBranchDelegate {
    func mergeDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.merge.failed", defaultValue: "Merge failed", bundle: .module))
    }

    // MARK: - Rename

    func renameBranchNewName(for branch: Ref) async -> String? {
        let form = FormSheet(title: LocalizedStringResource("branch.rename.title", defaultValue: "Rename \(branch.pill)", bundle: .module), confirm: LocalizedStringResource("branch.rename.confirm", defaultValue: "Rename", bundle: .module))
        form.addField(key: "name", label: LocalizedStringResource("branch.rename.newName", defaultValue: "New name", bundle: .module), value: branch.shortName)
        return await prompter.ask(form)?.value("name")
    }

    func renameBranchDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.branch.notRenamed", defaultValue: "Branch not renamed", bundle: .module))
    }

    // MARK: - Upstream

    func branchUpstreamChoice(for question: SetBranchUpstreamUseCase.Question) async -> SetBranchUpstreamUseCase.Choice? {
        let form = FormSheet(title: LocalizedStringResource("branch.upstream.title", defaultValue: "Upstream of \(question.branch.pill)", bundle: .module), confirm: LocalizedStringResource("common.apply", defaultValue: "Apply", bundle: .module))
        form.addRefPicker(key: "upstream", label: LocalizedStringResource("branch.upstream.remoteBranch", defaultValue: "Remote branch", bundle: .module), catalog: question.catalog, selection: question.suggested)
        if question.canRemove { form.addCheckbox(LocalizedStringResource("branch.upstream.remove", defaultValue: "Remove upstream", bundle: .module), checked: false) }
        guard let values = await prompter.ask(form) else { return nil }
        if question.canRemove, values.isChecked { return .remove }
        return values.selectedRef.map(SetBranchUpstreamUseCase.Choice.set)
    }

    func branchUpstreamDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.upstream.notSet", defaultValue: "Upstream not set", bundle: .module))
    }

    // MARK: - Deletion

    func deleteBranchShouldDelete(_ branch: Ref, with worktree: Worktree) async -> Bool {
        await prompter.confirm(LocalizedStringResource("branch.deleteWithWorktree.title", defaultValue: "Delete Branch and Worktree?", bundle: .module), names: RefString(names: [branch, worktree]), button: LocalizedStringResource("branch.deleteWithWorktree.confirm", defaultValue: "Delete Worktree and Branch", bundle: .module), destructive: true)
    }

    func confirmDeletingUnmerged(_ branch: Ref, unmergedCommits: Int) async -> Bool {
        await prompter.confirm(LocalizedStringResource("common.deleteNamed.title", defaultValue: "Delete \(branch.pill)?", bundle: .module, comment: "Dialog title; the branch or tag."), info: LocalizedStringResource("branch.deleteUnmerged.info", defaultValue: "Deleting it loses \(unmergedCommits) commits that are on no other branch.", bundle: .module), button: LocalizedStringResource("branch.deleteUnmerged.confirm", defaultValue: "Delete anyway", bundle: .module))
    }

    func confirmRemovingWithChanges(_ worktree: Worktree) async -> Bool {
        await prompter.confirm(LocalizedStringResource("worktree.remove.title", defaultValue: "Remove \(worktree.pill)?", bundle: .module), info: LocalizedStringResource("worktree.removeDirty.info", defaultValue: "Its uncommitted changes and untracked files will be lost.", bundle: .module), button: LocalizedStringResource("worktree.removeDirty.confirm", defaultValue: "Remove anyway", bundle: .module))
    }

    func deleteBranchShouldDeleteRemote(_ branch: Ref, on remote: Remote) async -> Bool {
        await prompter.confirm(LocalizedStringResource("common.deleteNamed.title", defaultValue: "Delete \(Ref.remoteBranch(branch.shortName, on: remote).pill)?", bundle: .module, comment: "Dialog title; the branch or tag."), button: LocalizedStringResource("branch.deleteRemote.confirm", defaultValue: "Delete on Remote", bundle: .module), destructive: true)
    }

    func deleteBranchTargets(_ deletion: BranchDeletion, with worktree: Worktree?) async -> [BranchDeletion.Target]? {
        guard let window = await context.lifecycle.windowWhenShown() else { return nil }
        return await BranchDeletionSheet.ask(deletion, with: worktree, on: window)
    }

    func removalDidFail(_ operation: DeleteBranchUseCase.Operation, _ failure: ActionRunner.Failure) {
        let title: LocalizedStringResource = switch operation {
        case .worktree: LocalizedStringResource("failure.worktree.notRemoved", defaultValue: "Worktree not removed", bundle: .module)
        case .localBranch: LocalizedStringResource("failure.branch.notDeleted", defaultValue: "Branch not deleted", bundle: .module)
        case .remoteBranch: LocalizedStringResource("failure.branch.remoteNotDeleted", defaultValue: "Remote branch not deleted", bundle: .module)
        case .branches: LocalizedStringResource("failure.branch.notAllDeleted", defaultValue: "Not all Branches deleted", bundle: .module)
        }
        report(failure, title: title)
    }

    // MARK: - Menu composition

    func branchMenuSections(_ ref: Ref, in place: MenuContext) -> MenuSections {
        let menu = BranchMenuContext(ref: ref, place: place, state: viewModel.state)
        let contributors: [any BranchMenuContributing] = [
            fastForward,
            pull,
            push,
            self,
            checkout,
            mergeBranch,
            rebaseOnto,
            renameBranch,
            setBranchUpstream,
            deleteBranch,
            removeWorktree,
            createBranch,
            createWorktree,
            createTag,
            copyCommands,
            remoteLinks,
        ]
        return contributors.reduce(MenuSections()) { $0 + $1.sections(for: menu) }
    }
}

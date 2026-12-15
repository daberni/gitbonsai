import Foundation
import GitBonsaiCore
import GitEngine
import System

/// What the worktree actions ask and tell in this tab: the texts, shown through the tab's prompter.
extension RepositoryViewController: WorktreeLockDelegate, RemoveWorktreeDelegate {
    // MARK: Decisions

    func worktreeLock(for worktree: Worktree) async -> WorktreeLockUseCase.Lock? {
        let form = FormSheet(title: LocalizedStringResource("worktree.lock.title", defaultValue: "Lock \(worktree.pill)", bundle: .module), confirm: LocalizedStringResource("worktree.lock.confirm", defaultValue: "Lock", bundle: .module))
        form.addField(key: "reason", label: LocalizedStringResource("worktree.lock.reason", defaultValue: "Reason (optional)", bundle: .module), required: false)
        guard let values = await prompter.ask(form) else { return nil }
        return WorktreeLockUseCase.Lock(reason: values.value("reason"))
    }

    private static let removeWorktreeButton = LocalizedStringResource("common.remove", defaultValue: "Remove", bundle: .module)

    func worktreeRemoval(of worktree: Worktree, unmergedCommits: Int) async -> RemoveWorktreeUseCase.Removal? {
        let info = unmergedCommits > 0 ? LocalizedStringResource("worktree.remove.unmergedInfo", defaultValue: "Deleting the branch as well loses \(unmergedCommits) commits that are on no other branch.", bundle: .module) : nil
        let form = FormSheet(title: LocalizedStringResource("worktree.remove.title", defaultValue: "Remove Worktree?", bundle: .module), names: RefString(worktree), info: info, confirm: Self.removeWorktreeButton, isDestructive: true)
        if let branch = worktree.branch { form.addCheckbox(LocalizedStringResource("worktree.remove.deleteBranch", defaultValue: "Also delete branch \(branch.pill)", bundle: .module), checked: false) }
        guard let values = await prompter.ask(form) else { return nil }
        return values.isChecked ? .withBranch : .worktreeOnly
    }

    func worktreeShouldRemoveLocked(_ worktree: Worktree) async -> Bool {
        let info: LocalizedStringResource = worktree.lockReason.map { reason -> LocalizedStringResource in LocalizedStringResource("worktree.removeLocked.infoReason", defaultValue: "Its folder is gone, but it is locked: \(reason)", bundle: .module) } ?? LocalizedStringResource("worktree.removeLocked.info", defaultValue: "Its folder is gone, but it is locked.", bundle: .module)
        return await prompter.confirm(LocalizedStringResource("worktree.removeLocked.title", defaultValue: "Remove locked Worktree?", bundle: .module), names: RefString(worktree), info: info, button: Self.removeWorktreeButton)
    }

    // MARK: Outcomes

    func worktreeLockDidFail(_ failure: ActionRunner.Failure, unlocking: Bool) {
        let title = unlocking
            ? LocalizedStringResource("failure.worktree.notUnlocked", defaultValue: "Worktree not unlocked", bundle: .module)
            : LocalizedStringResource("failure.worktree.notLocked", defaultValue: "Worktree not locked", bundle: .module)
        report(failure, title: title)
    }

    func worktreeRemovalDidFail(_ failure: ActionRunner.Failure, deletingBranch: Bool) {
        removalDidFail(deletingBranch ? .localBranch : .worktree, failure)
    }
}

// MARK: - Navigation

extension RepositoryViewController: BranchMenuContributing, WorktreeMenuContributing {
    func worktreeMenuSections(_ worktree: Worktree, isShown: Bool) -> MenuSections {
        let contributors: [any WorktreeMenuContributing] = [self, openRepository, removeWorktree, lockWorktree, copyCommands]
        return contributors.reduce(MenuSections()) { $0 + $1.sections(for: worktree, isShown: isShown) }
    }

    func switchToWorktree(at path: FilePath) {
        guard let worktree = viewModel.state.snapshot.worktree(at: path)?.worktree else { return }
        _ = onSwitchWorktree?(worktree)
    }

    private func canSwitch(to worktree: Worktree, isShown: Bool) -> Bool {
        !isShown && worktree.canBeOpened
    }

    func worktreeSwitchCommands() -> [Command] {
        let others = viewModel.state.snapshot.worktrees.map(\.worktree).filter { canSwitch(to: $0, isShown: $0 == viewModel.state.worktree) }
        let current = viewModel.state.worktree.path.name
        return [
            Command(.switchWorktree, context: current, disabledReason: others.isEmpty ? LocalizedStringResource("command.switchWorktree.noOther", defaultValue: "No other worktree", bundle: .module) : nil, action: .choose(placeholder: LocalizedStringResource("command.switchWorktree.searchPlaceholder", defaultValue: "Search worktrees", bundle: .module)) { [weak self] in
                others.map { worktree in
                    let folder = worktree.path.name
                    return Command(id: worktree.path.string, title: .verbatim(folder), glyph: .glyph(.worktree(worktree)), context: worktree.branch?.rawValue ?? String(localized: "common.detachedHead", defaultValue: "Detached HEAD", bundle: .module), action: .run { _ = self?.onSwitchWorktree?(worktree) })
                }
            })
        ]
    }

    func sections(for menu: BranchMenuContext) -> MenuSections {
        let ref = menu.ref
        guard ref.kind == .branch, !viewModel.state.isCheckedOut(ref), let worktree = viewModel.state.otherWorktree(checkingOut: ref), canSwitch(to: worktree, isShown: false) else { return MenuSections() }
        return MenuSections(goThere: [worktreeSwitchEntry(worktree)])
    }

    func sections(for worktree: Worktree, isShown: Bool) -> MenuSections {
        guard canSwitch(to: worktree, isShown: isShown) else { return MenuSections() }
        return MenuSections(goThere: [worktreeSwitchEntry(worktree)])
    }

    private func worktreeSwitchEntry(_ worktree: Worktree) -> MenuEntry {
        MenuEntry(LocalizedStringResource("worktree.action.switchTo", defaultValue: "Switch to Worktree \(worktree.pill)", bundle: .module)) { [weak self] in _ = self?.onSwitchWorktree?(worktree) }
    }
}

import Foundation
import GitBonsaiCore
import GitEngine

/// What the stash actions ask and tell in this tab: the texts, shown through the tab's prompter.
extension RepositoryViewController: CreateStashDelegate, ApplyStashDelegate, DropStashDelegate, BranchFromStashDelegate {
    // MARK: Decisions

    func stashNewStash() async -> (message: String?, includeUntracked: Bool)? {
        let form = FormSheet(title: LocalizedStringResource("stash.action.stashChanges", defaultValue: "Stash changes", bundle: .module), confirm: LocalizedStringResource("stash.form.confirm", defaultValue: "Stash", bundle: .module, comment: "Button that stashes the changes."))
        form.addField(key: "message", label: LocalizedStringResource("stash.form.message", defaultValue: "Message (optional)", bundle: .module), placeholder: String(localized: "stash.form.messagePlaceholder", defaultValue: "WIP", bundle: .module, comment: "Placeholder of a stash message: work in progress."), required: false)
        form.addCheckbox(LocalizedStringResource("stash.form.includeUntracked", defaultValue: "Include untracked files", bundle: .module), checked: true)
        guard let values = await prompter.ask(form) else { return nil }
        return (values.value("message"), values.isChecked)
    }

    func stashShouldDrop(_ stash: StashEntry) async -> Bool {
        await prompter.confirm(LocalizedStringResource("stash.drop.title", defaultValue: "Drop Stash?", bundle: .module), names: RefString(marked: stash.pill.marked + " " + stash.text), button: LocalizedStringResource("stash.drop.confirm", defaultValue: "Drop", bundle: .module, comment: "Button that deletes a stash."))
    }

    func stashBranchName(for stash: StashEntry) async -> String? {
        let form = FormSheet(title: LocalizedStringResource("stash.createBranch.title", defaultValue: "Create Branch from \(stash.pill)", bundle: .module), confirm: LocalizedStringResource("common.create", defaultValue: "Create", bundle: .module))
        form.addField(key: "name", label: LocalizedStringResource("common.name", defaultValue: "Name", bundle: .module), placeholder: "feature/…")
        let name = await prompter.ask(form)?.value("name")
        if name != nil { stashPanel.close() }
        return name
    }

    // MARK: Outcomes

    func stashDidStash(_ stash: NewStash?, undo: @escaping @MainActor () -> Void) {
        guard let stash else { return prompter.toast(RefString(LocalizedStringResource("stash.toast.nothingToStash", defaultValue: "Nothing to stash", bundle: .module))) }
        let undoAction = ToastAction(title: LocalizedStringResource("stash.toast.undo", defaultValue: "Undo Stash", bundle: .module), run: undo)
        prompter.toast(RefString(LocalizedStringResource("stash.toast.stashed", defaultValue: "Stashed: \(Pill.stash(stash.stash.text))", bundle: .module)), action: undoAction)
    }

    func stashDidUndoStash(_ stash: NewStash) {
        prompter.toast(RefString(LocalizedStringResource("stash.toast.undone", defaultValue: "Stash taken back: \(Pill.stash(stash.stash.text))", bundle: .module)))
    }

    func stashDidNotUndoStash(_ stash: NewStash, because reason: StashUndoError) {
        let text: LocalizedStringResource = switch reason {
        case .notNewest: LocalizedStringResource("stash.undo.notNewest", defaultValue: "Not undone: there is a newer stash by now; the stash stays in the list", bundle: .module)
        case .headMoved: LocalizedStringResource("stash.undo.headMoved", defaultValue: "Not undone: HEAD has moved since; the stash stays in the list", bundle: .module)
        case .workingTreeChanged: LocalizedStringResource("stash.undo.workingTreeChanged", defaultValue: "Not undone: the working directory has changed since; the stash stays in the list", bundle: .module)
        }
        prompter.toast(RefString(text))
    }

    func stashDidFail(_ operation: CreateStashUseCase.Operation, _ failure: ActionRunner.Failure) {
        let title: LocalizedStringResource = switch operation {
        case .stash: LocalizedStringResource("failure.stash.notCreated", defaultValue: "Stash not created", bundle: .module)
        case .undo: LocalizedStringResource("failure.stash.notUndone", defaultValue: "Stash not taken back", bundle: .module)
        }
        report(failure, title: title)
    }

    func stashApplyDidFail(_ failure: ActionRunner.Failure, isPop: Bool) {
        // A stash that applies with conflicts starts no operation, so the toast says what happened to the stash.
        guard case .stoppedOnConflicts(_, let files) = failure else {
            return report(failure, title: LocalizedStringResource("failure.stash.notApplied", defaultValue: "Stash not applied", bundle: .module))
        }
        if isPop {
            reportConflicts(LocalizedStringResource("failure.stash.poppedWithConflicts", defaultValue: "Stash applied with conflicts in \(files.count) files; it stays", bundle: .module))
        } else {
            reportConflicts(LocalizedStringResource("failure.stash.appliedWithConflicts", defaultValue: "Stash applied with conflicts in \(files.count) files", bundle: .module))
        }
    }

    func stashDropDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.stash.notDeleted", defaultValue: "Stash not deleted", bundle: .module))
    }

    func stashBranchDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.branch.notCreated", defaultValue: "Branch not created", bundle: .module))
    }

    /// Shows a stash's diff, from the stash's menu and the stash panel, which closes first.
    func showStashDiff(_ id: ObjectName) {
        guard let stash = viewModel.state.snapshot.stashesByCommit[id] else { return }
        stashPanel.close()
        showStash(stash)
    }

    func stashMenu(_ id: ObjectName) -> [[MenuEntry]] {
        let show = MenuEntry(LocalizedStringResource("stash.action.showDiff", defaultValue: "Show Diff", bundle: .module)) { [weak self] in self?.showStashDiff(id) }
        let contributors: [any StashMenuContributing] = [applyStash, dropStash, branchFromStash, copyCommands]
        let sections = contributors.reduce(MenuSections(goThere: [show])) { $0 + $1.sections(for: id, state: viewModel.state) }
        return menuGuardingHeadMoves(sections.groups)
    }
}

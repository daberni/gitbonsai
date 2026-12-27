import AppKit
import GitBonsaiCore
import GitEngine

extension RewordUseCase: CommitMenuContributing {
    /// ⌘E on the selected commit.
    func editMessageCommand(for selection: Commit?, branch: Ref?) -> Command {
        Command(.editMessage, subtitle: selection?.shortID, disabledReason: disabledReason(for: selection, branch: branch), action: .run { [weak self] in
            guard let selection else { return NSSound.beep() }
            self?.begin(selection)
        })
    }

    func sections(for row: CommitMenuContext, subject _: PillRef?) -> MenuSections {
        guard let branch = row.state.currentBranch else { return MenuSections() }
        let commit = row.commit
        var entry = MenuEntry.action(CommandSpec.editMessage.title, disabledBecause: disabledReason(for: commit, branch: branch)?.text) { [weak self] in self?.begin(commit) }
        entry.shortcut = .editMessage
        return MenuSections(change: [entry.movingHead])
    }

    /// Why ⌘E cannot edit the selected commit's message right now; nil when it can.
    private func disabledReason(for selection: Commit?, branch: Ref?) -> LocalizedStringResource? {
        guard let commit = selection else { return LocalizedStringResource("commit.editDisabled.noSelection", defaultValue: "No commit selected", bundle: .module) }
        if isEditing { return LocalizedStringResource("commit.editDisabled.alreadyEditing", defaultValue: "Already being edited", bundle: .module) }
        switch rebase.rewordAccess(for: commit) {
        case .allowed: return nil
        case let .disabled(blocker): return .verbatim(blocker.reason)
        case nil: return branch.map { LocalizedStringResource("commit.editDisabled.notInHistory", defaultValue: "Not in the history of \($0.shortName)", bundle: .module) } ?? LocalizedStringResource("common.detachedHead", defaultValue: "Detached HEAD", bundle: .module)
        }
    }
}

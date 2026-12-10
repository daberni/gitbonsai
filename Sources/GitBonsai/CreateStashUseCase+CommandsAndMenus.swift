import Foundation
import GitBonsaiCore
import GitEngine

extension CreateStashUseCase: CommandProvider {
    func commands(_ state: CommandRules.State) -> [Command] {
        return [
            Command(.stash, blocker: CommandRules.stash(state), action: .run { [weak self] in self?.stashNow(.includingUntracked) }),
            Command(.stashWithMessage, blocker: CommandRules.stash(state), action: .run { [weak self] in self?.stashWithMessage() }),
            Command(.stashStaged, blocker: CommandRules.stash(state, scope: .staged), action: .run { [weak self] in self?.stashNow(.staged) }),
        ]
    }

    private func stashNow(_ scope: StashScope) {
        stashNow(scope, message: Self.defaultMessage)
    }

    /// "WIP on <branch>: <subject of HEAD>", written into the repository in the interface language.
    private static func defaultMessage(branch: String?, subject: String) -> String {
        let place = branch ?? String(localized: "common.detachedHead", defaultValue: "Detached HEAD", bundle: .module)
        if subject.isEmpty { return String(localized: "stash.message.wip", defaultValue: "WIP on \(place)", bundle: .module, comment: "Stash message; the branch, or Detached HEAD.") }
        return String(localized: "stash.message.wipSubject", defaultValue: "WIP on \(place): \(subject)", bundle: .module, comment: "Stash message: the branch, or Detached HEAD, then the subject of HEAD.")
    }

    /// The toolbar's Stash menu: stashing everything at once is its default; the others ask for a message or take only the staged changes.
    func toolbarMenu(_ state: CommandRules.State) -> [[MenuEntry]] {
        var all = MenuEntry(LocalizedStringResource("stash.menu.all", defaultValue: "Stash all changes", bundle: .module)) { [weak self] in self?.stashNow(.includingUntracked) }
        all.toolTip = String(localized: "stash.menu.allToolTip", defaultValue: "\(StashScope.includingUntracked.commandLine) -m “WIP on <branch>: <HEAD>”", bundle: .module, comment: "Tooltip: the git command with the message it writes; <branch> and <HEAD> are placeholders.")
        all.disabledReason = CommandRules.stash(state)?.reason.text
        var message = MenuEntry(LocalizedStringResource("stash.action.withMessage", defaultValue: "Stash with Message…", bundle: .module)) { [weak self] in self?.stashWithMessage() }
        message.disabledReason = all.disabledReason
        var staged = MenuEntry(LocalizedStringResource("stash.action.stagedOnly", defaultValue: "Stash staged changes only", bundle: .module)) { [weak self] in self?.stashNow(.staged) }
        staged.toolTip = StashScope.staged.commandLine
        staged.disabledReason = CommandRules.stash(state, scope: .staged)?.reason.text
        return [[all, message, staged]]
    }
}

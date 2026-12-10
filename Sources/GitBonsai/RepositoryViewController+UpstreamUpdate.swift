import Foundation
import GitBonsaiCore
import GitEngine

/// What bringing a checked-out branch up to its remote branch asks and tells in this tab: the texts, shown through the tab's prompter.
extension RepositoryViewController: UpstreamUpdateDelegate {
    func upstreamUpdateChoice(forOwnCommitsOf branch: Ref, upstream: Ref, ownCommits: Int?, mode: PullMode) async -> UpstreamUpdateUseCase.OwnCommitsChoice {
        let name = branch.pill.marked
        let remote = upstream.pill.marked
        let join: String? = switch mode {
        case _ where ownCommits == nil, .fastForwardOnly: nil
        case .rebase: String(localized: "checkout.own.rebase", defaultValue: "Rebase onto \(upstream.shortName)", bundle: .module, comment: "Button; the argument is a remote branch.")
        case .merge: String(localized: "checkout.own.merge", defaultValue: "Merge \(upstream.shortName)", bundle: .module, comment: "Button; the argument is a remote branch.")
        }
        let title: LocalizedStringResource
        let info: LocalizedStringResource
        if let count = ownCommits {
            title = LocalizedStringResource("checkout.own.title", defaultValue: "\(name) has \(count) Commits of its own", bundle: .module)
            info = if join == nil {
                LocalizedStringResource("checkout.own.infoFastForwardOnly", defaultValue: "\(remote) has new commits too, and Pull is set to fast-forward only (git config pull.ff, pull.rebase). Keep the branch as it is, or reset to \(remote) and drop them.", bundle: .module)
            } else {
                LocalizedStringResource("checkout.own.infoJoin", defaultValue: "\(remote) has new commits too. Join them as Pull does, or reset to \(remote) and drop the own commits.", bundle: .module)
            }
        } else {
            title = LocalizedStringResource("checkout.older.title", defaultValue: "\(remote) is older than \(name)", bundle: .module)
            info = LocalizedStringResource("checkout.own.infoOlder", defaultValue: "Keep the newer commits, or reset to \(remote) and drop them.", bundle: .module)
        }
        let keep: Confirmation<UpstreamUpdateUseCase.OwnCommitsChoice>.Button = join == nil
            ? Confirmation.Button(title: String(localized: "checkout.own.keep", defaultValue: "Keep Commits", bundle: .module, comment: "Button that leaves the branch with its own commits."), choice: .keep)
            : .cancel
        let buttons = (join.map { [Confirmation.Button(title: $0, choice: .join)] } ?? []) + [Self.resetButton(upstream: upstream, lostCommits: ownCommits, choice: UpstreamUpdateUseCase.OwnCommitsChoice.reset), keep]
        return await prompter.confirm(Confirmation(title: title, info: info, buttons: buttons)).choice ?? .keep
    }

    func upstreamUpdateShouldReset(_ branch: Ref, to upstream: Ref, lostCommits: Int?) async -> Bool {
        let title = LocalizedStringResource("checkout.update.notUpdated", defaultValue: "\(branch.pill) not updated to \(upstream.pill)", bundle: .module)
        let reason = LocalizedStringResource("checkout.update.fastForwardOnly", defaultValue: "Both have commits of their own, and Pull is set to fast-forward only (git config pull.ff, pull.rebase). Pull with Merge or Rebase to join them.", bundle: .module)
        let notice = Confirmation(title: title, info: reason, buttons: [.ok, Self.resetButton(upstream: upstream, lostCommits: lostCommits, choice: true)], style: .informational)
        return await prompter.confirm(notice).isConfirmed
    }

    func upstreamUpdateDidStopOnConflicts(_ operation: OperationProgress.Kind, files: [String]) {
        reportConflicts(operation.conflictTitle(count: files.count))
    }

    func upstreamUpdateDidFail(_ error: Error, updating branch: Ref, to upstream: Ref) {
        prompter.report(error, title: LocalizedStringResource("checkout.update.notUpdated", defaultValue: "\(branch.pill) not updated to \(upstream.pill)", bundle: .module))
    }

    func upstreamUpdateDidReset(_ branch: Ref, to upstream: Ref) {
        prompter.toast(RefString(LocalizedStringResource("branch.reset.done", defaultValue: "\(branch.pill) reset to \(upstream.pill)", bundle: .module)))
    }

    func upstreamUpdateDidFail(_ error: Error, resetting branch: Ref, to upstream: Ref) {
        prompter.report(error, title: LocalizedStringResource("failure.branch.notReset", defaultValue: "\(branch.pill) not reset", bundle: .module))
    }

    /// "Reset to origin/x" names how many commits it drops when that is known, and that it drops some when the count is unknown (nil); plain text only, as buttons take no pills.
    private static func resetButton<Choice>(upstream: Ref, lostCommits: Int?, choice: Choice) -> Confirmation<Choice>.Button {
        let title = switch lostCommits {
        case nil: String(localized: "checkout.own.resetDroppingUnknown", defaultValue: "Reset to \(upstream.shortName), drop the own Commits", bundle: .module, comment: "Destructive button; the argument is a remote branch. The number of local commits it drops is not known.")
        case let count? where count > 0: String(localized: "checkout.own.resetDropping", defaultValue: "Reset to \(upstream.shortName), drop \(count) Commits", bundle: .module, comment: "Destructive button; a remote branch and the number of local commits it drops.")
        default: String(localized: "checkout.own.reset", defaultValue: "Reset to \(upstream.shortName)", bundle: .module, comment: "Destructive button; the argument is a remote branch.")
        }
        return Confirmation.Button(title: title, choice: choice, isDestructive: true)
    }
}

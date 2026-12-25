import Foundation
import GitBonsaiCore
import GitEngine

/// What pulling a branch from its menu asks and tells in this tab: the texts, shown through the tab's prompter.
extension RepositoryViewController: PullDelegate {
    private static let divergedBranchTitle = LocalizedStringResource("branch.diverged.title", defaultValue: "Branch and Upstream have diverged", bundle: .module)

    func pullBranchOfferSwitch(to worktree: Worktree, for diverged: DivergedBranch) async {
        let info = RefString(LocalizedStringResource("branch.pull.divergedInWorktree", defaultValue: "Pull in its worktree \(worktree.pill).", bundle: .module))
        let switchTo = Confirmation<Bool>.Button(title: String(localized: LocalizedStringResource("worktree.action.switchTo", defaultValue: "Switch to Worktree \(worktree.path.name)", bundle: .module)), choice: true)
        let question = Confirmation(title: RefString(Self.divergedBranchTitle), names: RefString(names: [diverged.branch, diverged.upstream], separator: " ↔ "), info: info, buttons: [switchTo, .cancel])
        guard await prompter.confirm(question).isConfirmed else { return }
        _ = onSwitchWorktree?(worktree)
    }

    func pullBranchWayOut(for diverged: DivergedBranch) async -> PullUseCase.DivergedWayOut? {
        func newCommits(_ count: Int) -> String {
            String(localized: "branch.pull.newCommits", defaultValue: "\(count) new commits", bundle: .module, comment: "One side's count in “Local has 2 new commits, origin/main has 1 new commit.”")
        }

        let counts = RefString(LocalizedStringResource("branch.pull.divergedInfo", defaultValue: "Local has \(newCommits(diverged.ahead)), the upstream \(newCommits(diverged.behind)).", bundle: .module))
        let checkout = Confirmation<PullUseCase.DivergedWayOut>.Button(title: String(localized: "branch.pull.checkoutAndPull", defaultValue: "Checkout and Pull…", bundle: .module), choice: .checkoutAndPull)
        let reset = Confirmation<PullUseCase.DivergedWayOut>.Button(title: String(localized: "branch.pull.resetTo", defaultValue: "Reset to \(diverged.upstream.shortName)", bundle: .module), choice: .reset, isDestructive: true)
        let question = Confirmation(title: RefString(Self.divergedBranchTitle), names: RefString(names: [diverged.branch, diverged.upstream], separator: " ↔ "), info: counts, buttons: [checkout, reset, .cancel])
        return await prompter.confirm(question).choice
    }

    func pullBranchDidFastForward(_ branch: Ref, by commits: Int, to upstream: Ref, in worktree: Worktree?) {
        let text = if let worktree {
            LocalizedStringResource("branch.pull.fastForwardedInWorktree", defaultValue: "Fast-forwarded \(branch.pill) by \(commits) commits to \(upstream.pill) (in worktree \(worktree.pill))", bundle: .module)
        } else {
            LocalizedStringResource("branch.pull.fastForwarded", defaultValue: "Fast-forwarded \(branch.pill) by \(commits) commits to \(upstream.pill)", bundle: .module)
        }
        prompter.toast(RefString(text))
    }

    func pullBranchIsUpToDate(_ branch: Ref, with upstream: Ref, ahead: Int) {
        let text = if ahead > 0 {
            LocalizedStringResource("branch.pull.upToDateUnpushed", defaultValue: "\(branch.pill) is up to date with \(upstream.pill), \(ahead) local commits not pushed yet", bundle: .module)
        } else {
            LocalizedStringResource("branch.pull.upToDate", defaultValue: "\(branch.pill) is up to date with \(upstream.pill)", bundle: .module)
        }
        prompter.toast(RefString(text))
    }

    func pullBranchDidReset(_ branch: Ref, to upstream: Ref) {
        prompter.toast(RefString(LocalizedStringResource("branch.reset.done", defaultValue: "\(branch.pill) reset to \(upstream.pill)", bundle: .module)))
    }

    func pullBranchDidFail(_ operation: PullUseCase.BranchOperation, _ error: Error, for branch: Ref) {
        let title: LocalizedStringResource = switch operation {
        case .pull: LocalizedStringResource("failure.branch.notPulled", defaultValue: "\(branch.pill) not pulled", bundle: .module)
        case .checkout: LocalizedStringResource("failure.checkout.notCheckedOut", defaultValue: "\(branch.pill) not checked out", bundle: .module)
        case .reset: LocalizedStringResource("failure.branch.notReset", defaultValue: "\(branch.pill) not reset", bundle: .module)
        }
        prompter.report(error, title: title)
    }

    // MARK: - Checked-out branch
    func pullDidStopDiverged(_ diverged: DivergedBranch?, error: GitError, retry: @escaping (PullMode) -> Void) {
        let summary: LocalizedStringResource = diverged.map { LocalizedStringResource("pull.diverged.infoCounts", defaultValue: "Local commits: \($0.ahead), new on \($0.upstream.pill): \($0.behind).", bundle: .module) } ?? .verbatim("")
        prompter.showSheet(title: LocalizedStringResource("pull.diverged.title", defaultValue: "Branches have diverged", bundle: .module), summary: summary, details: error.details, actions: [
            FailureAction(title: String(localized: "pull.diverged.rebase", defaultValue: "Pull using rebase", bundle: .module), choice: { retry(.rebase) }),
            FailureAction(title: String(localized: "pull.diverged.merge", defaultValue: "Pull using merge", bundle: .module), choice: { retry(.merge) }),
        ])
    }

    func pullDidStopOnConflicts(files: [String]) {
        let title = LocalizedStringResource("failure.pull.conflicts", defaultValue: "Pull stopped on conflicts in \(files.count) files", bundle: .module)
        reportConflicts(title)
    }

    func pullDidFail(_ error: Error) {
        prompter.report(error, title: LocalizedStringResource("failure.pull.failed", defaultValue: "Pull failed", bundle: .module))
    }
}

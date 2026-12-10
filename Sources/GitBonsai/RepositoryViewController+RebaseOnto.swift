import Foundation
import GitBonsaiCore
import GitEngine

/// What the one-click rebase tells in this tab.
extension RepositoryViewController: RebaseOntoDelegate {
    func rebaseOntoDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.rebase.failed", defaultValue: "Rebase failed", bundle: .module))
    }

    func rebaseOntoDidRebaseOwnCommits(of branch: Ref, count: Int, without reason: RebaseBase.Reason) {
        let commits = RefString(LocalizedStringResource("common.commitCount", defaultValue: "\(count) commits", bundle: .module))
        let leftOut = reason.leftOut
        prompter.toast(RefString(LocalizedStringResource("rebase.onto.toast.ownCommits", defaultValue: "Rebased only \(branch.pill)'s own \(commits.marked), \(leftOut.marked)", bundle: .module)))
    }
}

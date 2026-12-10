import Foundation
import GitBonsaiCore
import GitEngine

/// How a fast-forward ended, told in this tab: the texts, shown through the tab's prompter.
extension RepositoryViewController: FastForwardDelegate {
    func fastForwardDidSucceed(_ branch: Ref, by commits: Int, to target: FastForwardUseCase.Target) {
        let targetName = target.name
        prompter.toast(RefString(LocalizedStringResource("branch.fastForward.done", defaultValue: "Fast-forwarded \(branch.pill) by \(commits) commits to \(targetName.marked)", bundle: .module)))
    }

    func fastForwardDidNotMove(_ branch: Ref, to target: FastForwardUseCase.Target, because reason: FastForwardUseCase.Refusal) {
        let targetName = target.name
        let summary: LocalizedStringResource = switch reason {
        case .upToDate: LocalizedStringResource("branch.fastForward.upToDate", defaultValue: "\(branch.pill) already contains \(targetName.marked).", bundle: .module)
        case .diverged: LocalizedStringResource("branch.fastForward.diverged", defaultValue: "\(branch.pill) has commits that \(targetName.marked) does not have. Merge or rebase instead.", bundle: .module)
        }
        prompter.showSheet(title: LocalizedStringResource("failure.fastForward.failed", defaultValue: "\(branch.pill) not fast-forwarded", bundle: .module), summary: summary, details: nil)
    }

    func fastForwardDidFail(_ branch: Ref, _ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.fastForward.failed", defaultValue: "\(branch.pill) not fast-forwarded", bundle: .module))
    }
}

import Foundation
import GitBonsaiCore
import GitEngine

/// What the commit actions ask and tell in this tab: the texts, shown through the tab's prompter.
extension RepositoryViewController: CherryPickDelegate, RevertCommitDelegate, ResetDelegate, SavePatchDelegate {
    // MARK: Decisions

    func resetShouldProceed(losing loss: ResetUseCase.Loss, on branch: Ref, to commit: Commit, hint: PublishedRewrite?) async -> Bool {
        let title = switch loss {
        case .commits: LocalizedStringResource("commit.reset.losesCommits.title", defaultValue: "Reset Branch and lose Commits?", bundle: .module, comment: "Asked before a hard reset after which commits are on no branch any more.")
        case .localChanges: LocalizedStringResource("commit.reset.title", defaultValue: "Reset Branch and discard Changes?", bundle: .module)
        }
        let question = Confirmation<Bool>.question(title, names: RefString(names: [branch, commit.id], separator: " → "), info: hint?.text, confirm: LocalizedStringResource("common.reset", defaultValue: "Reset", bundle: .module, comment: "Button that resets a branch."))
        return await prompter.confirm(question).isConfirmed
    }

    func savePatchLocation(for commit: Commit, suggestedName: String) async -> URL? {
        await prompter.saveLocation(title: LocalizedStringResource("commit.savePatch.panelTitle", defaultValue: "Save Commit as Patch", bundle: .module), suggestedName: suggestedName)
    }

    // MARK: Outcomes

    func historyOperationDidSkip(_ report: OperationReport) {
        guard let toast = report.skippedStepsText else { return }
        prompter.toast(toast)
    }

    func cherryPickDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.cherryPick.failed", defaultValue: "Cherry-pick failed", bundle: .module))
    }

    func revertDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.revert.failed", defaultValue: "Revert failed", bundle: .module))
    }

    func resetDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.reset.failed", defaultValue: "Reset failed", bundle: .module))
    }

    func savePatchDidFail(_ error: Error) {
        prompter.report(error, title: LocalizedStringResource("failure.patch.notSaved", defaultValue: "Patch not saved", bundle: .module))
    }
}

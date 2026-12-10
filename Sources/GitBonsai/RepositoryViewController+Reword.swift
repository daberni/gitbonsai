import Foundation
import GitBonsaiCore
import GitEngine

/// How saving an edited commit message ended, told in this tab.
extension RepositoryViewController: RewordDelegate {
    func rewordDidStop(onFailedCommand command: String, output: String) {
        interactiveRebaseDidStop(onFailedCommand: command, output: output)
    }

    func rewordDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.reword.failed", defaultValue: "Couldn’t Change Message", bundle: .module))
    }
}

import Foundation
import GitBonsaiCore
import GitEngine

/// Presents the remote editor and reports failures in this tab.
extension RepositoryViewController: EditRemoteDelegate, RemoveRemoteDelegate {
    func remoteDetails(_ question: EditRemoteUseCase.Question) async -> EditRemoteUseCase.Request? {
        guard let window = await context.lifecycle.windowWhenShown() else { return nil }
        return await RemoteSheet(question).run(on: window)
    }

    func remoteEditDidFail(_ operation: EditRemoteUseCase.Operation, _ failure: ActionRunner.Failure) {
        let title: LocalizedStringResource = switch operation {
        case .add: LocalizedStringResource("failure.remote.notAdded", defaultValue: "Remote not added", bundle: .module)
        case .fetch: LocalizedStringResource("failure.fetch.failed", defaultValue: "Fetch failed", bundle: .module)
        case .edit: LocalizedStringResource("failure.remote.notChanged", defaultValue: "Remote not changed", bundle: .module)
        }
        report(failure, title: title)
    }

    func remoteRemovalDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.remote.notRemoved", defaultValue: "Remote not removed", bundle: .module))
    }

    func remoteMenu(_ remote: Remote) -> [[MenuEntry]] {
        [fetch.remoteMenu(remote, commandState), [editRemote.remoteMenuEntry(remote)], [removeRemote.remoteMenuEntry(remote)]]
    }
}

extension RepositoryViewController: FetchDelegate {
    func fetchDidFail(_ error: Error) {
        prompter.report(error, title: LocalizedStringResource("failure.fetch.failed", defaultValue: "Fetch failed", bundle: .module))
    }
}

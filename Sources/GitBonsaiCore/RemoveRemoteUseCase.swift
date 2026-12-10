import GitEngine

@MainActor
package protocol RemoveRemoteDelegate: AnyObject {
    func remoteRemovalDidFail(_ failure: ActionRunner.Failure)
}

@MainActor
package final class RemoveRemoteUseCase {
    package weak var delegate: (any RemoveRemoteDelegate)?
    private let context: RepositoryContext

    package init(context: RepositoryContext) {
        self.context = context
    }

    /// Runs without asking: the status line's Undo adds the remote back as it was and fetches it.
    package func remove(_ remote: Remote) {
        let context = context
        let note = "git remote remove \(remote)"
        context.runner.run(failed: { [weak self] failure in self?.delegate?.remoteRemovalDidFail(failure) }, note: note) { worktree in
            let removed = try await worktree.repository.removeRemoteKeepingConfig(remote)
            await MainActor.run { context.undoOffer = UndoHistory.Offer(step: .remote(removed), operation: note) }
        }
    }
}

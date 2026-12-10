import GitEngine

@MainActor
package protocol DeleteTagDelegate: AnyObject {
    func tagRemotesToDelete(_ tag: Ref, on candidates: [(remote: Remote, isChecked: Bool)], isUnmerged: Bool) async -> [Remote]?
    func tagShouldDelete(_ tag: Ref, on remote: Remote) async -> Bool
    func tagDeleteDidFail(_ failure: ActionRunner.Failure, on remote: Remote?)
}

@MainActor
package final class DeleteTagUseCase {
    package weak var delegate: (any DeleteTagDelegate)?
    package let state: RepositoryState
    private let runner: ActionRunner

    package init(context: RepositoryContext) {
        state = context.state
        runner = context.runner
    }

    private func failed(on remote: Remote? = nil) -> ActionRunner.FailureHandler {
        { [weak self] failure in self?.delegate?.tagDeleteDidFail(failure, on: remote) }
    }

    /// Asks as deleting a branch does: when no branch reaches the tag's commits, or when a remote may have the tag, which the question offers to delete there too. Otherwise it goes at once, undoable from the status line; Undo never brings back a remote's tag.
    package func delete(_ name: Ref, remoteCandidates deletions: [(remote: Remote, isChecked: Bool)]) {
        let repository = state.repository
        Task {
            let isUnmerged: Bool
            do {
                isUnmerged = try await repository.commitsOnlyIn(name) > 0
            } catch {
                delegate?.tagDeleteDidFail(.failed(error, retryStashed: nil), on: nil)
                return
            }
            var chosen: [Remote] = []
            if isUnmerged || !deletions.isEmpty {
                guard let remotes = await delegate?.tagRemotesToDelete(name, on: deletions, isUnmerged: isUnmerged) else { return }
                chosen = remotes
            }
            guard await runner.perform(failed: failed(), note: "git tag --delete \(name.shortName)", undo: UndoScope(refs: [name]), { try await $0.repository.deleteTag(name) }) == nil else { return }
            for remote in chosen { await runner.perform(failed: failed(on: remote), note: Self.deleteNote(name, on: remote)) { try await $0.repository.push(.delete(name, remote: remote)) } }
        }
    }

    private static func deleteNote(_ name: Ref, on remote: Remote) -> String { "git push \(remote) --delete \(name)" }

    /// A tag only on remotes is deleted per remote.
    package func deleteRemotely(_ name: Ref, on remote: Remote) {
        Task {
            guard await delegate?.tagShouldDelete(name, on: remote) == true else { return }
            runner.run(failed: failed(on: remote), note: Self.deleteNote(name, on: remote)) { try await $0.repository.push(.delete(name, remote: remote)) }
        }
    }
}

import GitEngine

@MainActor
package protocol RevertFileChangesDelegate: FileChangesDelegate {
    func revertFileChangesDidFail(_ failure: ActionRunner.Failure)
}

@MainActor
package final class RevertFileChangesUseCase {
    package weak var delegate: (any RevertFileChangesDelegate)?
    private let context: RepositoryContext

    package init(context: RepositoryContext) {
        self.context = context
    }

    /// Writes into the working tree only and never over local edits it cannot merge: git applies the whole patch or nothing.
    package func revertChanges(of commit: Commit, paths: [String]) {
        guard !paths.isEmpty else {
            delegate?.useCaseDidFinish(.declined)
            return
        }
        context.runner.run(failed: { self.delegate?.revertFileChangesDidFail($0) }, note: "git apply --reverse", then: { self.delegate?.filesDidChange() }, finished: { self.delegate?.useCaseDidFinish($0) }) { try await $0.revertChanges(of: commit, paths: paths) }
    }
}

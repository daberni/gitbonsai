import GitEngine
import System

@MainActor
package protocol CreateWorktreeDelegate: UseCaseDelegate {
    func showWorktreeCreation(from start: CreationStart?)
}

@MainActor
package final class CreateWorktreeUseCase {
    package enum Target: Equatable {
        case existingBranch(Ref)
        case newBranch(name: String, start: Revision)
        case detached(Revision)
    }

    package weak var delegate: (any CreateWorktreeDelegate)?
    private let runner: ActionRunner

    package init(context: RepositoryContext) {
        runner = context.runner
    }

    package func run(at path: FilePath, target: Target) async throws {
        let note: String
        let operation: @Sendable (Worktree) async throws -> Void
        switch target {
        case .existingBranch(let branch):
            note = "git worktree add"
            operation = { try await $0.repository.addWorktree(at: path, branch: branch) }
        case .newBranch(let name, let start):
            note = "git worktree add -b"
            operation = { try await $0.repository.addWorktree(at: path, revision: start, newBranch: .localBranch(name)) }
        case .detached(let start):
            note = "git worktree add --detach"
            operation = { try await $0.repository.addWorktree(at: path, revision: start, newBranch: nil) }
        }
        if let error = await runner.perform(failed: nil, note: note, operation) { throw error }
        delegate?.useCaseDidFinish(.succeeded)
    }
}

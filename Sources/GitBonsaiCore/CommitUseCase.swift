import GitEngine

/// Reports the commit outcome before the repository state is refreshed.
@MainActor
package protocol CommitDelegate: UseCaseDelegate {
    func commitDidSucceed()
    func commitDidFail(_ operation: CommitUseCase.Operation, _ failure: ActionRunner.Failure)
}

/// Writes a commit and refreshes the tab's repository state.
@MainActor
package final class CommitUseCase {
    package enum Operation {
        case commit
        case commitAll
        case amend

        @MainActor
        package func blocker(in state: CommandRules.State) -> CommandRules.Blocker? {
            switch self {
            case .commit: CommandRules.commit(state)
            case .commitAll: CommandRules.commitAll(state)
            case .amend: CommandRules.amend(state)
            }
        }

        fileprivate var command: String {
            switch self {
            case .commit: "git commit"
            case .commitAll: "git commit -a"
            case .amend: "git commit --amend"
            }
        }
    }

    package weak var delegate: (any CommitDelegate)?
    private let context: RepositoryContext

    package init(context: RepositoryContext) {
        self.context = context
    }

    /// `head` is the commit an amend replaces: the one whose message was loaded for editing.
    package func run(_ operation: Operation, message: String, signOff: Bool, amending head: ObjectName? = nil) async {
        let worktree = context.worktree
        let outcome: UseCaseOutcome
        do {
            // A soft reset can undo an amend without touching the working tree or index.
            let undo: UndoScope? = operation == .amend ? .reset(.soft) : nil
            try await context.write(undo: undo, operation: operation.command) {
                switch operation {
                case .commit:
                    try await worktree.commit(message: message, signOff: signOff)
                case .amend:
                    guard let head else { throw CommandRules.Blocker.noCommits }
                    try await worktree.commit(message: message, amend: head, signOff: signOff)
                case .commitAll:
                    try await worktree.commitAll(message: message, signOff: signOff)
                }
            }
            delegate?.commitDidSucceed()
            outcome = .succeeded
        } catch {
            delegate?.commitDidFail(operation, .failed(error, retryStashed: nil))
            outcome = .failed
        }
        await context.refresh()
        delegate?.useCaseDidFinish(outcome)
    }
}

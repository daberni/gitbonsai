import GitEngine

@MainActor
package protocol CreateStashDelegate: UseCaseDelegate {
    // MARK: Decisions

    /// The message of a new stash, nil for none, and whether untracked files go along; nil leaves it.
    func stashNewStash() async -> (message: String?, includeUntracked: Bool)?

    // MARK: Outcomes

    /// The changes are stashed, or there was nothing to stash (nil). `undo` takes the stash back.
    func stashDidStash(_ stash: NewStash?, undo: @escaping @MainActor () -> Void)
    func stashDidUndoStash(_ stash: NewStash)
    /// The stash just made stays, because something changed since.
    func stashDidNotUndoStash(_ stash: NewStash, because reason: StashUndoError)
    func stashDidFail(_ operation: CreateStashUseCase.Operation, _ failure: ActionRunner.Failure)
}

@MainActor
package final class CreateStashUseCase {
    package weak var delegate: (any CreateStashDelegate)?
    private let context: RepositoryContext

    package init(context: RepositoryContext) {
        self.context = context
    }

    package enum Operation { case stash, undo }

    /// Stashes without asking, under git's default style of message in the app's words; the delegate can offer to take it back.
    package func stashNow(_ scope: StashScope, message: @escaping (String?, String) -> String) {
        Task {
            let parts = await context.worktree.defaultStashMessageParts()
            await stash(message: message(parts.branch?.shortName, parts.subject), scope: scope)
        }
    }

    /// Asks for a message and whether untracked files go along, then stashes.
    package func stashWithMessage() {
        Task {
            guard let request = await delegate?.stashNewStash() else {
                delegate?.useCaseDidFinish(.declined)
                return
            }
            await stash(message: request.message, scope: request.includeUntracked ? .includingUntracked : .tracked)
        }
    }

    private func stash(message: String?, scope: StashScope) async {
        guard CommandRules.stash(context.state.commandState, scope: scope) == nil else {
            delegate?.useCaseDidFinish(.declined)
            return
        }
        let worktree = context.worktree
        do {
            let created = try await context.write(operation: scope.commandLine) { try await worktree.stash(message: message, scope: scope) }
            await context.refresh(notes: created == nil ? [] : [.command(scope.commandLine)])
            delegate?.stashDidStash(created) { [weak self] in
                guard let self, let created else { return }
                undo(created)
            }
            delegate?.useCaseDidFinish(created == nil ? .declined : .succeeded)
        } catch {
            await context.refresh()
            delegate?.stashDidFail(.stash, .failed(error, retryStashed: nil))
            delegate?.useCaseDidFinish(.failed)
        }
    }

    /// Pops the stash just made back, as long as nothing changed since; otherwise the delegate hears why it stays. Undoing is an action of its own and reports its own finish.
    private func undo(_ created: NewStash) {
        let worktree = context.worktree
        Task {
            do {
                try await context.write(operation: "git stash pop --index stash@{0}") { try await worktree.undo(.stash(created)) }
                await context.refresh(notes: [.command("git stash pop --index stash@{0}")])
                delegate?.stashDidUndoStash(created)
                delegate?.useCaseDidFinish(.succeeded)
            } catch let error as StashUndoError {
                delegate?.stashDidNotUndoStash(created, because: error)
                delegate?.useCaseDidFinish(.failed)
            } catch {
                await context.refresh()
                delegate?.stashDidFail(.undo, .failed(error, retryStashed: nil))
                delegate?.useCaseDidFinish(.failed)
            }
        }
    }
}

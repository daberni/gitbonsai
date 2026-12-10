import Foundation
import GitEngine

/// What squashing leaves to whoever runs it: the message it waits for, and that it could not be planned.
@MainActor
package protocol SquashDelegate: UseCaseDelegate {
    /// The message of the one commit that `count` commits become, starting from `proposed`; nil leaves it. `hint` is the status line's note on published commits it rewrites.
    func squashMessage(for count: Int, proposed: String, hint: PublishedRewrite?) async -> String?
    func squashDidFail(_ failure: ActionRunner.Failure)
}

/// Squashes the selected commits into one: the question for the combined message, and the run through the interactive rebase so commits above are replayed and Undo works.
@MainActor
package final class SquashUseCase {
    private let state: RepositoryState
    package weak var delegate: (any SquashDelegate)?
    private let interactiveRebase: InteractiveRebaseUseCase
    /// The commits selected in the history, in any order.
    package var selectedCommitIDs: (() -> [ObjectName])?

    package init(context: RepositoryContext, interactiveRebase: InteractiveRebaseUseCase) {
        state = context.state
        self.interactiveRebase = interactiveRebase
    }

    package func blocker(for selected: [ObjectName]) -> CommandRules.Blocker? {
        let line = (interactiveRebase.firstParentLine(to: nil) ?? []).map { (id: $0.id, parentCount: $0.parents.count) }
        return CommandRules.squash(state.commandState, selected: Set(selected), line: line)
    }

    /// Plans the squash, asks for the message and runs it. Uncommitted changes are stashed for it and brought back.
    package func squash(_ selected: [ObjectName]) {
        let worktree = state.worktree
        let hasLocalChanges = state.status?.entries.contains { !$0.isUntracked && !$0.isIgnored } ?? false
        Task {
            var plan: RebasePlan
            do {
                plan = try await worktree.squashPlan(selected)
            } catch {
                delegate?.squashDidFail(.failed(error, retryStashed: nil))
                delegate?.useCaseDidFinish(.failed)
                return
            }
            guard let oldest = plan.steps.first?.commit else {
                delegate?.useCaseDidFinish(.declined)
                return
            }
            let count = selected.count
            let hint = await state.publishedRewrite(by: plan.base)
            guard let message = await delegate?.squashMessage(for: count, proposed: plan.messages[oldest.id] ?? "", hint: hint) else {
                delegate?.useCaseDidFinish(.declined)
                return
            }
            plan.messages[oldest.id] = message.trimmingCharacters(in: .whitespacesAndNewlines)
            plan.autostash = hasLocalChanges
            interactiveRebase.start(plan, command: "git rebase -i (squash \(oldest.shortID) +\(count - 1))", published: hint, ended: { self.delegate?.useCaseDidFinish($0) })
        }
    }
}

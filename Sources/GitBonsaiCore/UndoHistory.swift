import Foundation
import GitEngine

/// Which refs a local operation may move besides HEAD, and the mode of a reset it runs.
package struct UndoScope {
    var refs: [Ref] = []
    var reset: ResetMode?

    static let head = UndoScope()

    package static func branch(_ branch: Ref) -> UndoScope { UndoScope(refs: [branch]) }

    static func reset(_ mode: ResetMode) -> UndoScope { UndoScope(reset: mode) }
}

extension CheckoutTarget {
    /// A checkout moves HEAD; one that creates a branch moves that branch too.
    var undoScope: UndoScope {
        switch self {
        case .localBranch, .commit: .head
        case .remoteBranch(_, let branch), .newBranch(let branch, _): .branch(branch)
        }
    }
}

/// How undoing ended, where it did not go through.
@MainActor
package protocol UndoHistoryDelegate: AnyObject {
    func undoHistoryDidFail(_ failure: ActionRunner.Failure)
}

/// The last local operation that can be undone: a rebase, cherry-pick, revert, merge, reset, amend, checkout, branch or tag deletion, the removal of a remote, and an interactive rebase of the app.
/// Local operations run without asking, because this puts the refs back; it is offered only while HEAD and the refs are still where the operation left them.
@MainActor
package final class UndoHistory {
    /// The last local operation of the tab that can be undone, with the git command it ran.
    package struct Offer: Equatable {
        package let step: UndoStep
        package let operation: String
    }

    private let context: RepositoryContext
    /// The operation offered for undo; nil hides the offer.
    package private(set) var pending: Offer?
    /// Called whenever `pending` changes.
    package var onChange: (() -> Void)?
    /// Called once for each operation this tab just ran that can be undone; not for an earlier one that is offered again.
    package var onNewOffer: ((Offer) -> Void)?
    /// The last operation `onNewOffer` heard of.
    private var announced: Offer?
    package weak var delegate: (any UndoHistoryDelegate)?
    /// Each update starts a new check; only the latest one may change the offer.
    private var generation = 0

    package init(context: RepositoryContext) {
        self.context = context
    }

    /// Picks up a rebase git has finished since and checks whether the last operation can still be undone; called on every read of the repository.
    package func update() {
        generation += 1
        let current = generation
        let worktree = context.worktree
        let offer = context.undoOffer
        Task {
            let rebase = await worktree.finishedInteractiveRebase()
            var found: Offer?
            // An interactive rebase that finished after the offer was made is the newer operation.
            if rebase == nil, let offer, await worktree.canUndo(offer.step) {
                found = offer
            } else if let last = await worktree.lastRebaseUndo() {
                found = Offer(step: .rebase(last), operation: "git rebase --interactive")
            }
            guard current == generation else { return }
            if found != offer, context.undoOffer == offer { context.undoOffer = nil }
            pending = found
            onChange?()
            guard let found, rebase != nil || found == offer, found != announced else { return }
            announced = found
            onNewOffer?(found)
        }
    }

    package func undo() {
        guard let pending else { return }
        self.pending = nil
        context.undoOffer = nil
        onChange?()
        context.runner.run(failed: { [weak self] failure in self?.delegate?.undoHistoryDidFail(failure) }, note: pending.step.commandLine, focus: .followHead) { try await $0.undo(pending.step) }
    }
}

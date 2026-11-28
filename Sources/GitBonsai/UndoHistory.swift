import AppKit
import GitEngine

/// The last local operation of the tab that can be undone, with the git command it ran.
struct UndoOffer: Equatable {
    let step: UndoStep
    let operation: String
}

/// Which refs a local operation may move besides HEAD, and the mode of a reset it runs.
struct UndoScope {
    var refs: [Ref] = []
    var reset: ResetMode?

    static let head = UndoScope()

    static func branch(_ branch: Ref) -> UndoScope { UndoScope(refs: [branch]) }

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

extension GraphViewModel {
    /// Runs `body` and, when it moved HEAD or a ref of `scope`, offers to undo it; nil runs it without.
    func withUndoPoint<T>(scope: UndoScope?, operation: String, _ body: () async throws -> T) async throws -> T {
        guard let scope else { return try await body() }
        let point = await worktree.undoPoint(watching: scope.refs, reset: scope.reset)
        let result = try await body()
        if let finished = await worktree.finishUndoPoint(point) { undoOffer = UndoOffer(step: .refs(finished), operation: operation) }
        return result
    }
}

/// "Undo" in the status line after a local operation that lost no commits: a rebase, cherry-pick, revert, merge, reset, amend, checkout, branch or tag deletion, the removal of a remote, and an interactive rebase of the app.
/// Local operations run without asking, because this puts the refs back; it is offered only while HEAD and the refs are still where the operation left them.
@MainActor
final class UndoHistory {
    let button = NSButton(title: String(localized: "history.undo.button", defaultValue: "Undo", bundle: .module, comment: "Status line button that undoes the last local operation."), target: nil, action: nil)
    private let viewModel: GraphViewModel
    private let runner: ActionRunner
    private var pending: UndoOffer?
    /// Each update starts a new check; only the latest one may change the button.
    private var generation = 0

    init(context: RepositoryContext) {
        viewModel = context.model
        runner = context.runner
        button.bezelStyle = .accessoryBarAction
        button.controlSize = .small
        button.font = Theme.caption
        button.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(pressed)
        button.isHidden = true
    }

    /// Picks up a rebase git has finished since and checks whether the last operation can still be undone; called on every read of the repository.
    func update() {
        generation += 1
        let current = generation
        let worktree = viewModel.worktree
        let offer = viewModel.undoOffer
        Task {
            let rebase = await worktree.finishedInteractiveRebase()
            var found: UndoOffer?
            // An interactive rebase that finished after the offer was made is the newer operation.
            if rebase == nil, let offer, await worktree.canUndo(offer.step) {
                found = offer
            } else if let last = await worktree.lastRebaseUndo() {
                found = UndoOffer(step: .rebase(last), operation: "git rebase --interactive")
            }
            guard current == generation else { return }
            if found != offer, viewModel.undoOffer == offer { viewModel.undoOffer = nil }
            pending = found
            show()
        }
    }

    private func show() {
        button.isHidden = pending == nil
        guard let pending else {
            button.toolTip = nil
            return
        }
        if case .rebase(let undo) = pending.step {
            let sha = undo.before.short
            button.toolTip = String(localized: "rebase.undo.toolTip", defaultValue: "Resets \(undo.shortBranch ?? "HEAD") to where it was before the rebase (ORIG_HEAD \(sha))", bundle: .module)
        } else {
            button.toolTip = String(localized: "history.undo.toolTip", defaultValue: "Undoes \(pending.operation) (\(pending.step.commandLine))", bundle: .module, comment: "Tooltip of the status line's Undo; the arguments are git commands.")
        }
    }

    @objc private func pressed() {
        guard let pending else { return }
        self.pending = nil
        viewModel.undoOffer = nil
        show()
        let failure = LocalizedStringResource("failure.undo.failed", defaultValue: "Not undone", bundle: .module)
        runner.run(failure: failure, note: pending.step.commandLine, focus: .followHead) { try await $0.undo(pending.step) }
    }
}

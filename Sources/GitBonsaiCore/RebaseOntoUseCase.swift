import Foundation
import GitEngine

/// What the one-click rebase tells whoever runs it.
@MainActor
package protocol RebaseOntoDelegate: HistoryOperationDelegate, ChangesLeftInStashReporting {
    /// The rebase went through; the local changes conflicted on their way back and stay in git's autostash.
    func rebaseOntoDidFail(_ failure: ActionRunner.Failure)
    /// The plain rebase finished without stopping.
    /// The rebase moved only the `count` commits of `branch` itself and left behind what `reason` names.
    func rebaseOntoDidRebaseOwnCommits(of branch: Ref, count: Int, without reason: RebaseBase.Reason)
}

/// Rebasing the current branch from a commit. On a commit outside the branch: a one-click rebase that moves only the branch's own commits when their base is clear, and the interactive rebase onto the commit.
/// On a commit of the branch: the interactive rebase in place. Both forms share one detection and run through the interactive rebase engine, so the status line can undo them.
/// Rewriting published commits only gets the hint in the status line, as everywhere else.
@MainActor
package final class RebaseOntoUseCase {
    package weak var delegate: (any RebaseOntoDelegate)?
    private let state: RepositoryState
    package let interactive: InteractiveRebaseUseCase
    private let runner: ActionRunner

    package init(context: RepositoryContext, interactive: InteractiveRebaseUseCase) {
        state = context.state
        self.interactive = interactive
        runner = context.runner
    }

    /// Runs the fallback when Git cannot use an interactive todo.
    private func runPlainRebase(_ command: String, _ hint: PublishedRewrite?, _ operation: @escaping @Sendable (Worktree) async throws -> OperationReport?) {
        let failed: ActionRunner.FailureHandler = { failure in self.delegate?.rebaseOntoDidFail(failure) }
        let skipped: (OperationReport) -> Void = { report in self.delegate?.historyOperationDidSkip(report) }
        var leftInStash: Task<Void, Never>?
        runner.runHistoryOperation(note: command, published: hint, failed: failed, skipped: skipped, completed: { [self] report in
            if report?.localChangesConflicted == true {
                let worktree = state.worktree
                leftInStash = Task { self.delegate?.changesLeftInStash(await .autostash(in: worktree)) }
            } else if let report {
                skipped(report)
            }
        }, finished: { outcome in
            guard let pending = leftInStash else {
                self.delegate?.useCaseDidFinish(outcome)
                return
            }
            Task {
                await pending.value
                self.delegate?.useCaseDidFinish(.failed)
            }
        }, operation)
    }

    /// How the current branch can be rebased onto a commit.
    package enum Offer {
        /// The commit is on the branch: the interactive rebase rewrites in place, unless something stands in the way.
        case inPlace(InteractiveRebaseUseCase.Blocker?)
        /// The commit is off the branch and can be the target of either form of rebase.
        case onto
    }

    /// Nil on a descendant of HEAD: the rebase would only fast-forward, which a fast-forward does.
    package func offer(for commit: Commit) -> Offer? {
        if isDescendantOfHead(commit) { return nil }
        if state.history.isReachableFromHead(commit.id) { return .inPlace(interactive.inPlaceBlocker(for: commit)) }
        return .onto
    }

    /// Starts looking for the base of `branch` against `commit`; started before the rebase is offered, so both of its forms wait for one answer.
    package func detectBase(of branch: Ref, onto commit: Commit, targetRef: Ref?) -> Task<RebaseBaseDetection, Never> {
        let worktree = state.worktree
        return Task.detached { await worktree.repository.detectRebaseBase(of: branch, onto: commit.id, targetRef: targetRef) }
    }

    /// HEAD is an ancestor of `commit`, as far as the history is loaded: a rebase onto it would only fast-forward.
    private func isDescendantOfHead(_ commit: Commit) -> Bool {
        guard let head = state.headSHA, head != commit.id else { return false }
        return state.history.reachable(from: commit.id).contains(head)
    }

    /// What the one-click rebase from `base` leaves behind. A former tip of the target branch itself means the target was rewritten, like a fork point.
    private static func leftOut(by base: RebaseBase, target: Ref?) -> RebaseBase.Reason {
        if case .branch(let name) = base.reason, name == target { return .forkPoint(name) }
        return base.reason
    }

    // MARK: Running

    /// The one-click rebase of `branch` onto a ref's tip, started from the branch instead of a commit: the same detection and the same choice.
    package func rebase(_ branch: Ref, onto ref: Ref) {
        let worktree = state.worktree
        guard let target = state.snapshot.refs.commit(of: ref) else {
            delegate?.useCaseDidFinish(.declined)
            return
        }
        Task {
            let detection = await worktree.repository.detectRebaseBase(of: branch, onto: target, targetRef: ref)
            await rebase(branch, onto: target, targetRef: ref, detection: detection)
        }
    }

    /// The one-click form. A base found without doubt moves only the branch's own commits (`--onto`), and the delegate hears what stayed behind; an ambiguous base, or none better than the merge base, runs a plain `git rebase <target>`.
    /// A merge in the range or a fast-forward also goes to plain `git rebase`.
    package func rebase(_ branch: Ref, onto target: ObjectName, targetRef: Ref?, detection: RebaseBaseDetection) async {
        let worktree = state.worktree
        guard case .detected(let base) = detection else {
            let hint = await state.publishedRewrite(by: target)
            return runPlainRebase("git rebase", hint) { worktree in try await Signposts.measure("rebase", branch.shortName) { try await worktree.rebase(onto: target) } }
        }
        let leftOut = Self.leftOut(by: base, target: targetRef)
        do {
            let range = try await worktree.rebaseRange(onto: target, detection: detection)
            var plan = RebasePlan(range: range, branches: await worktree.repository.stackedBranches(in: range.commits))
            plan.autostash = true
            let hint = await state.publishedRewrite(by: range.base)
            interactive.start(plan, command: InteractiveRebaseUseCase.command(plan), published: hint, finished: {
                self.delegate?.rebaseOntoDidRebaseOwnCommits(of: branch, count: base.moving, without: leftOut)
            }, ended: { self.delegate?.useCaseDidFinish($0) })
        } catch {
            let hint = await state.publishedRewrite(by: base.commit)
            runPlainRebase("git rebase --onto \(target.short) \(base.commit.short)", hint) { worktree in try await Signposts.measure("rebase", branch.shortName) { try await worktree.rebase(onto: target, upstream: base.commit, branch: branch) } }
        }
    }
}

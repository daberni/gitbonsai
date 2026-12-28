import Foundation
import GitEngine

/// What a push leaves to whoever runs it: the decisions it waits for, and how it ended when it did not go through. "Pull and Push again" hands the pull to `PullUseCase`, whose delegate answers for it.
@MainActor
package protocol PushDelegate: UseCaseDelegate {
    // MARK: Decisions

    /// The remote and the branch's name there for the first push of `branch`, which sets its upstream; nil leaves it.
    func pushUpstream(forFirstPushOf branch: Ref, remotes: [Remote]) async -> (remote: Remote, branch: String)?
    /// The push was rejected with `error` because `upstream` has commits that `branch` lacks. `canPullFirst` is true only when Pull is available for this branch and upstream; `.pullAndPushAgain` is not on offer otherwise.
    func pushChoice(forRejected branch: Ref, upstream: Ref, canPullFirst: Bool, error: GitError) async -> PushUseCase.RejectedChoice

    // MARK: Outcomes

    /// The forced push was refused because `upstream` moved since the last fetch; its new commits are fetched by now and show in the history.
    func pushDidRefuseForce(to upstream: Ref, _ error: Error)
    func pushDidFail(_ operation: PushUseCase.Operation, _ error: Error)
}

/// Pushing: the checked-out branch to its upstream or a first push that sets one, any other local branch, and tags. A rejected push offers to pull first or to overwrite with `--force-with-lease`.
@MainActor
package final class PushUseCase {
    /// What to do about a push the remote rejected because it has commits the branch lacks.
    package enum RejectedChoice {
        /// Pull in the user's pull mode, then push again.
        case pullAndPushAgain
        /// Overwrite the remote branch with `--force-with-lease`, which still refuses when the remote moved since the last fetch.
        case forceWithLease
        case leave
    }

    private let fetchUseCase: FetchUseCase
    private let pull: PullUseCase
    private let context: RepositoryContext
    /// Without one nothing is asked: a first push does not start, a rejected push is left, and outcomes go untold.
    package weak var delegate: (any PushDelegate)?

    package init(context: RepositoryContext, fetchUseCase: FetchUseCase, pull: PullUseCase) {
        self.context = context
        self.fetchUseCase = fetchUseCase
        self.pull = pull
    }

    /// How a local branch named by its ref is pushed.
    package enum BranchPush {
        case toUpstream(Upstream)
        /// It has no upstream yet; the first push asks for one.
        case first
    }

    /// Nil for anything but a local branch, and for one without upstream while no remote is configured.
    package func push(offeredFor ref: Ref) -> BranchPush? {
        guard ref.kind == .branch else { return nil }
        if let upstream = context.state.snapshot.refs.branch(ref)?.upstream { return .toUpstream(upstream) }
        return remotes.isEmpty ? nil : .first
    }

    /// How the checked-out branch is pushed.
    package enum CurrentPush {
        case toUpstream(Ref, Upstream)
        /// It has no upstream yet, or HEAD is detached (`branch` is nil).
        case first(branch: Ref?)
    }

    package var offeredForCurrent: CurrentPush {
        if let branch = context.state.currentBranchState, let upstream = branch.upstream { return .toUpstream(branch.ref, upstream) }
        return .first(branch: context.state.currentBranch)
    }

    package var remotes: [Remote] { context.state.snapshot.remotes }

    /// The push of `branch` to its upstream as git runs it, for whoever shows the command line.
    package static func variant(_ branch: Ref, to upstream: Upstream) -> PushVariant {
        .branch(branch, remote: upstream.remote, remoteBranch: upstream.branch, setUpstream: false, forceWithLease: false)
    }

    package enum Operation { case push, forcePush, pushTags }

    // MARK: Push

    /// The checked-out branch to its upstream, or its first push when it has none.
    package func pushCurrent() {
        guard CommandRules.push(context.state.commandState) == nil else { return finish(.declined) }
        guard case .toUpstream(let branch, let upstream) = offeredForCurrent else { return firstPush() }
        push(branch, to: upstream)
    }

    package func push(_ branch: Ref, to upstream: Upstream) {
        push(Self.variant(branch, to: upstream), upstream: upstream.trackingBranch)
    }

    /// A rejection because the remote has other commits offers to pull first and push again, or to overwrite with `--force-with-lease`, which still refuses when the remote moved since the last fetch.
    /// The push ends after the step the user chose.
    package func push(_ variant: PushVariant, upstream: Ref) {
        Task { [self] in finish(await pushOrRecover(variant, upstream: upstream)) }
    }

    private func pushOrRecover(_ variant: PushVariant, upstream: Ref) async -> UseCaseOutcome {
        await run(variant, .push) { [self] error in
            guard error.kind == .rejectedNonFastForward, case .branch(let branch, let remote, let remoteBranch, let setUpstream, false) = variant else { return nil }
            let canPullFirst = branch == context.state.currentBranch && context.state.currentUpstream == upstream && CommandRules.pull(context.state.commandState) == nil
            switch await delegate?.pushChoice(forRejected: branch, upstream: upstream, canPullFirst: canPullFirst, error: error) ?? .leave {
            case .pullAndPushAgain:
                guard canPullFirst else { return .declined }
                // The pull's own delegate hears how it ended.
                guard await pull.invoke(PullVariant(mode: context.state.snapshot.defaultPullMode)) else { return .failed }
                return await pushOrRecover(variant, upstream: upstream)
            case .forceWithLease:
                return await forcePush(.branch(branch, remote: remote, remoteBranch: remoteBranch, setUpstream: setUpstream, forceWithLease: true), upstream: upstream)
            case .leave:
                return .declined
            }
        }
    }

    private func forcePush(_ variant: PushVariant, upstream: Ref) async -> UseCaseOutcome {
        await run(variant, .forcePush) { [self] error in
            guard error.kind == .staleLease else { return nil }
            // The history shows what is new on the remote, so nothing is overwritten unseen; the status line names the fetch.
            if case .branch(_, let remote, _, _, _) = variant { _ = await fetchUseCase.fetch(.remote(remote, prune: false)) }
            delegate?.pushDidRefuseForce(to: upstream, error)
            return .failed
        }
    }

    /// The first push of `branch`, the checked-out one by default, to the remote and under the name the delegate gives; the push sets the upstream.
    package func firstPush(of branch: Ref? = nil) {
        guard let branch = branch ?? context.state.currentBranch, CommandRules.pushToRemote(context.state.commandState) == nil else { return finish(.declined) }
        Task { [self] in
            guard let target = await delegate?.pushUpstream(forFirstPushOf: branch, remotes: remotes) else { return finish(.declined) }
            let variant = PushVariant.branch(branch, remote: target.remote, remoteBranch: .localBranch(target.branch), setUpstream: true, forceWithLease: false)
            finish(await pushOrRecover(variant, upstream: .remoteBranch(target.branch, on: target.remote)))
        }
    }

    package func pushTags(to remote: Remote) {
        Task { [self] in finish(await run(.tags(remote: remote), .pushTags) { _ in nil }) }
    }

    private func finish(_ outcome: UseCaseOutcome) {
        delegate?.useCaseDidFinish(outcome)
    }

    /// Runs a push and refreshes the tab. `handle` may take over a failure and returns how it ended when it did; otherwise the delegate hears of it.
    /// The push has ended by then: a question about its failure must not keep a push showing as under way.
    private func run(_ variant: PushVariant, _ operation: Operation, handle: (GitError) async -> UseCaseOutcome?) async -> UseCaseOutcome {
        let repository = context.state.repository
        guard CommandRules.pushToRemote(context.state.commandState) == nil else { return .declined }
        guard let error = await context.state.remoteActivity.run(.push, command: variant.commandLine, { [self] in await pushAndRefresh(variant, repository: repository) }) else { return .succeeded }
        if let gitError = error as? GitError, let outcome = await handle(gitError) { return outcome }
        delegate?.pushDidFail(operation, error)
        return .failed
    }

    /// The error of a push that failed; nil when it went through or was cancelled.
    private func pushAndRefresh(_ variant: PushVariant, repository: Repository) async -> (any Error)? {
        let start = ContinuousClock.now
        do {
            try await Signposts.measure("push", variant.commandLine) { try await repository.push(variant) }
            await context.refresh(notes: [.completed(variant.commandLine, elapsed: start.duration(to: .now))])
        } catch is CancellationError {
            await context.refreshAfterCancel(variant.commandLine)
        } catch {
            await context.refresh()
            return error
        }
        return nil
    }
}

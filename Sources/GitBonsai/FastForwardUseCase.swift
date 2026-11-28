import AppKit
import GitEngine

/// Fast-forwarding the checked-out branch to a ref or commit, from the menus of refs and commits and from the command bar.
/// An entry is offered only when the target contains the branch, as far as the loaded history tells; git still refuses anything but a fast-forward.
@MainActor
final class FastForwardUseCase {
    enum Target {
        case ref(Ref, at: ObjectName)
        case commit(ObjectName)
    }

    let viewModel: GraphViewModel
    private let prompter: any Prompting

    init(context: RepositoryContext) {
        viewModel = context.model
        prompter = context.prompter
    }

    // MARK: Menu

    /// "Fast-Forward main to dev" for the checked-out branch, when the target contains it. Other branches are not offered: they move with their Pull entry or after a checkout.
    func entry(to target: Target) -> MenuEntry? {
        guard let current = viewModel.currentBranch, canFastForwardCurrent(to: Self.sha(of: target)) else { return nil }
        let title: LocalizedStringResource = switch target {
        case .ref: LocalizedStringResource("checkout.choice.fastForward", defaultValue: "Fast-Forward \(current.pill) to \(Self.name(of: target).marked)", bundle: .module)
        case .commit: LocalizedStringResource("commit.menu.fastForward", defaultValue: "Fast-Forward \(current.pill) to this Commit", bundle: .module)
        }
        return MenuEntry(title) { [weak self] in self?.fastForward(to: target) }
    }

    /// "Fast-Forward old to main" for another local branch that HEAD's history contains: the one move of a branch that is not checked out here, always to HEAD.
    func toHeadEntry(for ref: Ref) -> MenuEntry? {
        guard ref.kind == .branch, !viewModel.isCheckedOut(ref), let current = viewModel.currentBranch, let head = viewModel.headSHA, let branchHead = viewModel.commit(of: ref) else { return nil }
        guard CommandRules.fastForwardToHead(branch: ref, currentBranch: current, branchHead: branchHead, head: head, reachableFromHead: reachable(from: head)) == nil else { return nil }
        let title = LocalizedStringResource("branch.menu.fastForwardToHead", defaultValue: "Fast-Forward \(ref.pill) to \(current.pill)", bundle: .module)
        return MenuEntry(title) { [weak self] in self?.fastForwardToHead(ref, current: current) }
    }

    /// Whether the checked-out branch is a strict ancestor of `sha`; merging or rebasing onto it would only fast-forward then.
    func canFastForwardCurrent(to sha: ObjectName) -> Bool {
        guard viewModel.currentBranch != nil, let head = viewModel.headSHA else { return false }
        return CommandRules.fastForward(branchHead: head, target: sha, reachableFromTarget: reachable(from: sha)) == nil
    }

    /// One menu asks for the same target several times; the walk is linear in the loaded history, so its result is kept until the history changes.
    private func reachable(from sha: ObjectName) -> Set<ObjectName> {
        let key = ReachableKey(target: sha, commits: viewModel.history.commitCount, refresh: viewModel.appliedRefresh, generation: viewModel.loadGeneration)
        if let cached = reachableCache, cached.key == key { return cached.set }
        let set = viewModel.history.reachable(from: sha)
        reachableCache = (key, set)
        return set
    }

    private struct ReachableKey: Equatable {
        let target: ObjectName
        let commits: Int
        let refresh: Int
        let generation: Int
    }

    private var reachableCache: (key: ReachableKey, set: Set<ObjectName>)?

    // MARK: Running

    /// Local changes always come along (`--autostash`). An untracked file in the way, which the autostash leaves alone, gets git's refusal with the offer to stash it and try again.
    /// The status line can undo the move; the carried changes stay in the working tree then.
    func fastForward(to target: Target) {
        guard let branch = viewModel.currentBranch else { return }
        let worktree = viewModel.worktree
        let revision = Self.revision(of: target)
        let targetName = Self.name(of: target)
        Task {
            do {
                let result = try await viewModel.withUndoPoint(scope: .head, operation: "git merge --ff-only \(revision)") { try await worktree.fastForwardCurrentBranch(to: revision) }
                let summary = RefString(LocalizedStringResource("branch.fastForward.done", defaultValue: "Fast-forwarded \(branch.pill) by \(result.commits) commits to \(targetName.marked)", bundle: .module))
                await viewModel.refresh(note: summary.plain + " · " + result.commandLine, focus: .followHead)
                if result.localChangesConflicted {
                    await prompter.reportConflictingReturn(of: Self.autostash, in: worktree)
                } else {
                    prompter.toast(summary)
                }
            } catch let error as FastForwardError {
                await viewModel.refresh(note: nil, focus: .followHead)
                let reason: LocalizedStringResource? = switch error {
                case .notFastForward: LocalizedStringResource("branch.fastForward.diverged", defaultValue: "\(branch.pill) has commits that \(targetName.marked) does not have. Merge or rebase instead.", bundle: .module)
                case .upToDate: LocalizedStringResource("branch.fastForward.upToDate", defaultValue: "\(branch.pill) already contains \(targetName.marked).", bundle: .module)
                case .detachedHead, .isCurrentBranch: nil
                }
                prompter.report(error, title: Self.failure(branch), summary: reason)
            } catch {
                await viewModel.refresh(note: nil, focus: .followHead)
                let runner = ActionRunner(context: viewModel, prompter: prompter)
                let retry = GitFailureText.isBlockedByLocalChanges(error) ? [runner.stashAndRetry(failure: Self.failure(branch), conflict: nil, note: "git merge --ff-only \(revision)", undo: .head, then: nil) { _ = try await $0.fastForwardCurrentBranch(to: revision) }] : []
                prompter.report(error, title: Self.failure(branch), actions: retry)
            }
        }
    }

    /// The name git gives the stash of `--autostash`, which stays when the changes conflict on their way back.
    static let autostash = "autostash"

    /// A branch checked out nowhere can be put back from the status line; one checked out in another worktree is not, because Undo would move its ref without its files.
    func fastForwardToHead(_ branch: Ref, current: Ref) {
        let worktree = viewModel.worktree
        let inWorktree = viewModel.branchesInOtherWorktrees[branch] != nil
        let current = RefString(marked: current.pill.marked)
        Task {
            do {
                let (result, _) = try await viewModel.withUndoPoint(scope: inWorktree ? nil : .branch(branch), operation: "git fetch . HEAD:\(branch)") { try await worktree.fastForwardBranchToHead(branch) }
                let summary = RefString(LocalizedStringResource("branch.fastForward.done", defaultValue: "Fast-forwarded \(branch.pill) by \(result.commits) commits to \(current.marked)", bundle: .module))
                await viewModel.refresh(note: summary.plain + " · " + result.commandLine, focus: .keepSelection)
                prompter.toast(summary)
            } catch let error as FastForwardError {
                await viewModel.refresh(note: nil, focus: .keepSelection)
                let reason: LocalizedStringResource? = switch error {
                case .notFastForward: LocalizedStringResource("branch.fastForward.diverged", defaultValue: "\(branch.pill) has commits that \(current.marked) does not have. Merge or rebase instead.", bundle: .module)
                case .upToDate: LocalizedStringResource("branch.fastForward.upToDate", defaultValue: "\(branch.pill) already contains \(current.marked).", bundle: .module)
                case .detachedHead, .isCurrentBranch: nil
                }
                prompter.report(error, title: Self.failure(branch), summary: reason)
            } catch {
                await viewModel.refresh(note: nil, focus: .keepSelection)
                prompter.report(error, title: Self.failure(branch))
            }
        }
    }

    private static func failure(_ branch: Ref) -> LocalizedStringResource {
        LocalizedStringResource("failure.fastForward.failed", defaultValue: "\(branch.pill) not fast-forwarded", bundle: .module)
    }

    // MARK: Targets

    static func sha(of target: Target) -> ObjectName {
        switch target {
        case .ref(_, let commit): commit
        case .commit(let id): id
        }
    }

    static func name(of target: Target) -> RefString {
        switch target {
        case .ref(let ref, _): RefString(marked: RefMenus.pillName(of: ref))
        case .commit(let id): RefString(marked: id.pill.marked)
        }
    }

    private static func revision(of target: Target) -> Revision {
        switch target {
        case .ref(let ref, _): ref.revision
        case .commit(let id): id.revision
        }
    }
}

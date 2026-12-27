import AppKit
import Foundation
import GitBonsaiCore
import GitEngine

/// The command bar and context menus share target availability and the action that runs it.
extension FastForwardUseCase: CommandProvider, BranchMenuContributing, CommitMenuContributing {
    func commands(_ state: CommandRules.State) -> [Command] {
        [Command(.fastForward, subtitle: state.branch?.shortName, blocker: CommandRules.movingCurrentBranch(state), action: .choose(placeholder: LocalizedStringResource("checkout.command.searchPlaceholder", defaultValue: "Search Branches", bundle: .module)) { [weak self] in self?.choices() ?? [] })]
    }

    func sections(for menu: BranchMenuContext) -> MenuSections {
        let ref = menu.ref
        let snapshot = menu.snapshot
        guard ref.kind == .branch || menu.remote != nil else { return MenuSections() }
        let moveCurrent = snapshot.refs.commit(of: ref).flatMap { entry(to: .ref(ref, at: $0)) }
        return MenuSections(integrate: [moveCurrent, entry(movingToHead: ref, snapshot: snapshot)].compactMap { $0 })
    }

    /// The branch pill already provides the named fast-forward on this row.
    func sections(for row: CommitMenuContext, subject _: PillRef?) -> MenuSections {
        let commit = row.commit
        let hasBranch = row.pills.contains { if case .branch = $0 { true } else { false } }
        guard !hasBranch, let moveHere = entry(to: .commit(commit.id)) else { return MenuSections() }
        return MenuSections(integrate: [moveHere])
    }

    /// The command bar shows unavailable branches with their reason.
    private func choices() -> [Command] {
        guard let current = state.currentBranch, state.headSHA != nil else { return [] }
        let snapshot = state.snapshot
        let refs = snapshot.refs
        let targets = refs.branches.map { ($0.ref, $0.commit) } + refs.remoteTrackingBranches.map { ($0.ref, $0.commit) }
        return targets.compactMap { ref, commit in
            let isLocal = ref.kind == .branch
            guard ref != current else { return nil }
            let target = FastForwardUseCase.Target.ref(ref, at: commit)
            let glyph: NSImage = isLocal ? .localBranch(checkedOutIn: snapshot.worktreesByBranch[ref]) : .cloud
            return Command(id: ref.rawValue, title: .verbatim(ref.shortName), icon: glyph, blocker: state.fastForwardBlocker(to: target.commitID), action: .run(action(to: target)))
        }
    }

    private func entry(to target: FastForwardUseCase.Target) -> MenuEntry? {
        guard let branch = state.currentBranch, state.fastForwardBlocker(to: target.commitID) == nil else { return nil }
        let title: LocalizedStringResource = switch target {
        case .ref: LocalizedStringResource("checkout.choice.fastForward", defaultValue: "Fast-Forward \(branch.pill) to \(target.name.marked)", bundle: .module)
        case .commit: LocalizedStringResource("commit.menu.fastForward", defaultValue: "Fast-Forward \(branch.pill) to this Commit", bundle: .module)
        }
        return MenuEntry(title, action: action(to: target)).movingHead
    }

    /// A different local branch can move forward to HEAD without switching the tab's checkout.
    private func entry(movingToHead branch: Ref, snapshot: RepositorySnapshot) -> MenuEntry? {
        guard branch.kind == .branch, let current = state.currentBranch, let head = state.headSHA, let branchHead = snapshot.refs.commit(of: branch) else { return nil }
        guard CommandRules.fastForwardToHead(branch: branch, currentBranch: current, branchHead: branchHead, head: head, reachableFromHead: state.history.reachable(from: head)) == nil else { return nil }
        let title = LocalizedStringResource("branch.menu.fastForwardToHead", defaultValue: "Fast-Forward \(branch.pill) to \(current.pill)", bundle: .module)
        return MenuEntry(title) { [weak self] in self?.fastForwardToHead(branch, current: current) }
    }

    private func action(to target: FastForwardUseCase.Target) -> @MainActor () -> Void {
        { [weak self] in self?.fastForward(to: target) }
    }
}

extension FastForwardUseCase.Target {
    /// The target as a pill, for a sentence that names it.
    var name: RefString {
        switch self {
        case .ref(let ref, _): RefString(ref)
        case .commit(let id): RefString(id)
        }
    }
}

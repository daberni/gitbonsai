import GitBonsaiCore
import AppKit
import GitEngine
import System

/// "Go to Ref…" (⇧⌘O): every branch, remote branch, tag, worktree and stash in the command bar; ⏎ selects its commit and shows it in the sidebar, ⌥⏎ checks it out.
extension HistoryViewController {
    func jumpToTag(_ name: Ref) {
        if let commit = viewModel.state.snapshot.refs.tag(name)?.commit { navigate(to: commit) }
    }

    func jumpToTagEntry(_ name: Ref) -> MenuEntry {
        MenuEntry(LocalizedStringResource("tag.menu.jumpToCommit", defaultValue: "Jump to Commit", bundle: .module)) { [weak self] in self?.jumpToTag(name) }
    }

    func goToRefCommands(sidebar: SidebarView, checkout: CheckoutUseCase, switchWorktree: @escaping @MainActor (FilePath) -> Void) -> [Command] {
        [Command(.goToRef, action: .choose(placeholder: LocalizedStringResource("command.goToRef.searchPlaceholder", defaultValue: "Search Branches, Tags, Worktrees and Stashes · ⌥⏎ checks out", bundle: .module)) { [weak self, weak sidebar, weak checkout] in
            guard let self, let sidebar, let checkout else { return [] }
            return refEntries(sidebar: sidebar, checkout: checkout, switchWorktree: switchWorktree)
        })]
    }

    private func refEntries(sidebar: SidebarView, checkout: CheckoutUseCase, switchWorktree: @escaping @MainActor (FilePath) -> Void) -> [Command] {
        let worktrees = viewModel.state.snapshot.worktrees.map { (worktree: $0.worktree, isCurrent: $0.worktree == viewModel.state.worktree) }
        return RefJump.targets(refs: viewModel.state.snapshot.refs, checkedOut: viewModel.state.currentBranch, worktrees: worktrees, stashes: viewModel.state.snapshot.stashes).map { target in
            let blocker: CommandRules.Blocker?
            let activate: @MainActor () -> Void
            if case .worktree(let path, let isCurrent) = target.kind {
                blocker = isCurrent ? .checkedOut : nil
                activate = { if !isCurrent { switchWorktree(path) } }
            } else if let checkoutTarget = target.checkoutTarget {
                blocker = checkout.blocker(for: checkoutTarget)
                activate = { [weak checkout] in checkout?.perform(checkoutTarget) }
            } else {
                blocker = .notCheckoutable
                activate = {}
            }
            let entry = RefEntry(target: target, pill: Self.pill(for: target), strand: strand(of: target.commit), checkoutBlocked: blocker?.reason.text, checkout: activate)
            var command = Command(id: target.id, title: .verbatim(target.name), glyph: .glyph(glyph(for: target)), context: Self.context(of: target), action: .run { [weak self, weak sidebar] in
                if let commit = target.commit { self?.navigate(to: commit) }
                sidebar?.reveal(target)
            })
            command.ref = entry
            return command
        }
    }

    /// The colour of the commit's strand in the history, so the pill looks as it does there; muted for a commit not loaded yet.
    private func strand(of commit: ObjectName?) -> NSColor {
        guard let row = commit.flatMap(viewModel.state.history.rowIndex(of:)) else { return Theme.inkMuted }
        return Theme.strand(viewModel.state.history.rows[row].color)
    }

    private static func pill(for target: RefJump.Target) -> PillModel {
        let isHead = target.kind == .localBranch(isHead: true)
        let ref: PillRef = switch target.kind {
        case .localBranch: .branch(target.name)
        case .tag: .tag(target.name)
        default: .other(target.name)
        }
        return PillModel(name: target.name, glyphs: [], isHead: isHead, ref: ref)
    }

    /// The sidebar's glyphs: check where checked out, laptop, cloud, tag, bonsai, stash bowl.
    private func glyph(for target: RefJump.Target) -> Glyph {
        switch target.kind {
        case .localBranch(let isHead): isHead ? .check : .localBranch(checkedOutIn: target.ref.flatMap { viewModel.state.snapshot.worktreesByBranch[$0] })
        case .remoteBranch: .cloud
        case .tag: .tag
        case .worktree(let path, _): viewModel.state.snapshot.worktrees.first { $0.worktree.path == path }.map { .worktree($0.worktree) } ?? .bonsaiLinked
        case .stash: .stashBowl
        }
    }

    /// Short SHA, then what else names the ref: the worktree's branch, the stash's message.
    private static func context(of target: RefJump.Target) -> String? {
        let sha = target.commit?.short
        let parts = [sha, target.detail].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

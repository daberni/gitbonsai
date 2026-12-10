import Foundation
import GitBonsaiCore
import GitEngine

extension RepositoryViewController {
    func rowMenu(for id: ObjectName) -> [[MenuEntry]] {
        guard let row = viewModel.state.history.rowIndex(of: id) else { return [] }
        switch viewModel.state.history.kinds[row] {
        case .stash: return stashMenu(id)
        case .wip: return staging.workingDirectoryMenu()
        case .commit, .merge: return commitMenuContext(at: row).map(historyMenu) ?? []
        }
    }

    func pillMenu(for id: ObjectName, ref: PillRef) -> [[MenuEntry]] {
        guard let row = viewModel.state.history.rowIndex(of: id), let context = commitMenuContext(at: row) else { return [] }
        return historyMenu(context, refs: refSections(ref, row: context), subject: ref)
    }

    private func commitMenuContext(at row: Int) -> CommitMenuContext? {
        let kind = viewModel.state.history.kinds[row]
        guard kind == .commit || kind == .merge else { return nil }
        let commit = viewModel.state.history.commits[row]
        let id = commit.id
        let snapshot = viewModel.state.snapshot
        let branch = viewModel.state.currentBranch
        let isHead = viewModel.state.headSHA == id
        let pills = PillModel.pills(for: snapshot.refsByCommit[id] ?? [], in: snapshot.refs, checkedOut: branch, snapshot: snapshot, current: viewModel.state.worktree, at: id, detachedHead: branch == nil && isHead)
        return CommitMenuContext(commit: commit, pills: pills.map(\.ref), state: viewModel.state, isHead: isHead, isReachableFromHead: viewModel.state.history.isReachableFromHead(id))
    }

    private func historyMenu(_ row: CommitMenuContext) -> [[MenuEntry]] {
        let subjects = row.pills.compactMap { ref -> (ref: PillRef, sections: MenuSections)? in
            let sections = refSections(ref, row: row)
            return sections.isEmpty ? nil : (ref, sections)
        }
        if subjects.count == 1, let subject = subjects.first, case .branch = subject.ref {
            return historyMenu(row, refs: subject.sections, subject: subject.ref)
        }
        let submenus = subjects.map { MenuEntry(Self.title(of: $0.ref), submenu: $0.sections.groups) }
        return historyMenu(row, refs: MenuSections(refs: submenus), subject: nil)
    }

    private func historyMenu(_ row: CommitMenuContext, refs: MenuSections, subject: PillRef?) -> [[MenuEntry]] {
        let commit = commitMenuSections(row, subject: subject)
        return menuGuardingHeadMoves((refs + commit).groups)
    }

    /// A branch pill joins a local branch and its same-named remote branches: the local branch's entries fill the groups, each remote branch leads as a submenu titled with its pill.
    /// A pill with a single remote branch and no local one fills the groups with that remote branch's entries.
    private func refSections(_ ref: PillRef, row: CommitMenuContext) -> MenuSections {
        switch ref {
        case .branch(let name):
            let (local, remotes) = row.branches(named: name)
            if local == nil, remotes.count == 1, let remote = remotes.first { return branchMenuSections(remote, in: .historyPill) }
            let submenus = remotes.compactMap { remote -> MenuEntry? in
                let sections = branchMenuSections(remote, in: .historyPill)
                guard !sections.isEmpty else { return nil }
                return MenuEntry(RefString(remote), submenu: sections.groups)
            }
            return MenuSections(refs: worktreeSubmenu(of: local, row: row) + submenus) + (local.map { branchMenuSections($0, in: .historyPill) } ?? MenuSections())
        case .tag(let name):
            return tagMenuSections(.tag(name), commit: row.commit.id)
        case .detachedHead:
            // HEAD is the commit itself; the commit section has everything it offers.
            return MenuSections()
        case .worktree(let path):
            guard let info = row.snapshot.worktree(at: path) else { return MenuSections() }
            return worktreeMenuSections(info.worktree, isShown: info.worktree == row.state.worktree, in: .historyPill)
        case .other(let name):
            return copyCommands.otherRef(name)
        }
    }

    /// A branch checked out in another worktree leads with that worktree's menu as a submenu titled with its pill; the branch's own section already switches there.
    private func worktreeSubmenu(of local: Ref?, row: CommitMenuContext) -> [MenuEntry] {
        guard let local, let worktree = row.snapshot.worktreesByBranch[local], worktree != row.state.worktree else { return [] }
        let sections = worktreeMenuSections(worktree, isShown: false, in: .branchSubmenu)
        return [MenuEntry(RefString(Pill.worktree(worktree.path.name)), submenu: sections.groups)]
    }

    private static func title(of ref: PillRef) -> RefString {
        switch ref {
        case .branch(let name): RefString(Ref.localBranch(name))
        case .tag(let name): RefString(Ref.tag(name))
        case .detachedHead: RefString(verbatim: "HEAD")
        case .worktree(let path): RefString(Pill.worktree(path.name))
        case .other(let name): RefString(verbatim: name)
        }
    }

    private func commitMenuSections(_ row: CommitMenuContext, subject: PillRef?) -> MenuSections {
        // "Edit Commit Message" leads the entries that change the commit.
        let contributors: [any CommitMenuContributing] = [
            inlineReword,
            fastForward,
            checkout,
            rebaseOnto,
            cherryPick,
            reset,
            revertCommit,
            interactiveRebase,
            copyCommands,
            savePatch,
            createBranch,
            createWorktree,
            createTag,
            squash,
        ]
        let sections = history.comparisonSections(for: row.commit)
        return contributors.reduce(sections) { $0 + $1.sections(for: row, subject: subject) }
    }
}

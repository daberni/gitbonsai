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

    /// The detail panel's actions for a commit or merge row: the same entries, rules and menu as the row's context menu.
    func detailActions(for id: ObjectName) -> DetailView.CommitActions? {
        guard let row = viewModel.state.history.rowIndex(of: id), let context = commitMenuContext(at: row) else { return nil }
        let entries = menuGuardingHeadMoves([[cherryPick.entry(for: context), createBranch.creationEntry(start: .commit(context.commit))]])[0]
        return DetailView.CommitActions(cherryPick: entries[0], createBranch: entries[1]) { [weak self] in self?.rowMenu(for: id) ?? [] }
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
            return MenuSections(refs: submenus) + (local.map { branchMenuSections($0, in: .historyPill) } ?? MenuSections())
        case .tag(let name):
            return tagMenuSections(.tag(name), commit: row.commit.id)
        case .detachedHead:
            // HEAD is the commit itself; the commit section has everything it offers.
            return MenuSections()
        case .worktree(let path):
            // The worktree's own actions live in the sidebar; the history only switches there.
            guard let info = row.snapshot.worktree(at: path) else { return MenuSections() }
            return sections(for: info.worktree, isShown: info.worktree == row.state.worktree)
        case .other(let name):
            return copyCommands.otherRef(name)
        }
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

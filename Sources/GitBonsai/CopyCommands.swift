import Foundation
import GitBonsaiCore
import GitEngine

@MainActor
struct CopyCommands: CommandProvider, BranchMenuContributing, CommitMenuContributing, TagMenuContributing, StashMenuContributing, WorktreeMenuContributing {
    private let pasteboard: Pasteboard

    init(pasteboard: Pasteboard) {
        self.pasteboard = pasteboard
    }

    func commands(_ state: CommandRules.State) -> [Command] {
        return [
            Command(.copyBranch, context: state.branch?.shortName, blocker: CommandRules.copyBranchName(state), action: .run { [pasteboard] in
                if let branch = state.branch { pasteboard.copy(branch.shortName) }
            }),
            Command(.copyHead, context: state.headSHA?.short, blocker: CommandRules.copyHead(state), action: .run { [pasteboard] in
                if let sha = state.headSHA { pasteboard.copy(sha.rawValue) }
            }),
        ]
    }

    func sections(for row: CommitMenuContext, subject _: PillRef?) -> MenuSections {
        MenuSections(copy: [sha(row.commit.id)])
    }

    /// ⌥ turns "Copy path" into "Copy full path"; several paths go to the pasteboard one per line.
    func fileItems(_ selections: [FileSelection], state: RepositoryState) -> [MenuEntry] {
        let relative = MenuEntry(LocalizedStringResource("files.menu.copyPath", defaultValue: "Copy path", bundle: .module)) { [pasteboard] in pasteboard.copy(selections.map(\.path).joined(separator: "\n")) }
        var full = MenuEntry(LocalizedStringResource("files.menu.copyFullPath", defaultValue: "Copy full path", bundle: .module)) { [weak state, pasteboard] in
            guard let state else { return }
            let root = URL(fileURLWithPath: state.worktree.path.string)
            pasteboard.copy(selections.map { root.appendingPathComponent($0.path).path }.joined(separator: "\n"))
        }
        full.isOptionAlternate = true
        return [relative, full]
    }

    private func sha(_ sha: ObjectName) -> MenuEntry {
        MenuEntry(LocalizedStringResource("commit.menu.copySHA", defaultValue: "Copy \(sha.pill)", bundle: .module)) { [pasteboard] in pasteboard.copy(sha.rawValue) }
    }

    /// "Copy <branch>" copies the ref's own name, also where remotes have a branch of the same name.
    func sections(for menu: BranchMenuContext) -> MenuSections {
        let ref = menu.ref
        guard ref.kind == .branch || (menu.remote != nil && !menu.sharesLocalPill) else { return MenuSections() }
        let name = MenuEntry(LocalizedStringResource("branch.menu.copyName", defaultValue: "Copy \(ref.pill.marked)", bundle: .module)) { [pasteboard] in pasteboard.copy(ref.shortName) }
        guard menu.place == .sidebar, let commit = menu.remote?.commit ?? menu.snapshot.refs.branch(ref)?.commit else { return MenuSections(copy: [name]) }
        return MenuSections(copy: [name, sha(commit)])
    }

    func sections(for worktree: Worktree, isShown _: Bool, in _: WorktreeMenuPlace) -> MenuSections {
        guard !worktree.isPrunable else { return MenuSections() }
        let path = worktree.path.string
        return MenuSections(copy: [MenuEntry(LocalizedStringResource("worktree.menu.copyPath", defaultValue: "Copy Path", bundle: .module)) { [pasteboard] in pasteboard.copy(path) }])
    }

    func otherRef(_ name: String) -> MenuSections {
        MenuSections(copy: [MenuEntry(LocalizedStringResource("branch.menu.copyName", defaultValue: "Copy \(name)", bundle: .module)) { [pasteboard] in pasteboard.copy(name) }])
    }

    func sections(for name: Ref, commit _: ObjectName?, state _: RepositoryState) -> MenuSections {
        MenuSections(copy: [copyTag(name)])
    }

    func copyTag(_ name: Ref) -> MenuEntry {
        MenuEntry(LocalizedStringResource("tag.action.copyName", defaultValue: "Copy Tag", bundle: .module)) { [pasteboard] in pasteboard.copy(name.shortName) }
    }

    func sections(for id: ObjectName, state _: RepositoryState) -> MenuSections {
        MenuSections(copy: [sha(id)])
    }
}

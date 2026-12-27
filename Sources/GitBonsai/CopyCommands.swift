import Foundation
import GitBonsaiCore
import GitEngine

@MainActor
struct CopyCommands: CommandProvider, BranchMenuContributing, CommitMenuContributing, TagMenuContributing, StashMenuContributing, WorktreeMenuContributing {
    private let pasteboard: Pasteboard
    private let prompter: any Prompting

    init(pasteboard: Pasteboard, prompter: any Prompting) {
        self.pasteboard = pasteboard
        self.prompter = prompter
    }

    /// Puts `text` on the pasteboard and confirms it with a toast that names what was copied.
    func copy(_ text: String, toast: RefString) {
        pasteboard.copy(text)
        prompter.toast(toast)
    }

    func commands(_ state: CommandRules.State) -> [Command] {
        return [
            Command(.copyBranch, subtitle: state.branch?.shortName, blocker: CommandRules.copyBranchName(state), action: .run { [self] in
                if let branch = state.branch { copyName(of: branch) }
            }),
            Command(.copyHead, subtitle: state.headSHA?.short, blocker: CommandRules.copyHead(state), action: .run { [self] in
                if let sha = state.headSHA { copySHA(sha) }
            }),
        ]
    }

    func sections(for row: CommitMenuContext, subject _: PillRef?) -> MenuSections {
        MenuSections(copy: [sha(row.commit.id)])
    }

    /// ⌥ turns "Copy path" into "Copy full path"; several paths go to the pasteboard one per line.
    func fileItems(_ selections: [FileSelection], state: RepositoryState) -> [MenuEntry] {
        let relative = MenuEntry(LocalizedStringResource("files.menu.copyPath", defaultValue: "Copy path", bundle: .module)) { [self] in copyPaths(selections.map(\.path)) }
        var full = MenuEntry(LocalizedStringResource("files.menu.copyFullPath", defaultValue: "Copy full path", bundle: .module)) { [weak state, self] in
            guard let state else { return }
            let root = URL(fileURLWithPath: state.worktree.path.string)
            copyPaths(selections.map { root.appendingPathComponent($0.path).path })
        }
        full.isOptionAlternate = true
        return [relative, full]
    }

    private func sha(_ sha: ObjectName) -> MenuEntry {
        MenuEntry(LocalizedStringResource("commit.menu.copySHA", defaultValue: "Copy SHA \(sha.pill)", bundle: .module)) { [self] in copySHA(sha) }
    }

    /// "Copy <branch>" copies the ref's own name, also where remotes have a branch of the same name.
    func sections(for menu: BranchMenuContext) -> MenuSections {
        let ref = menu.ref
        guard ref.kind == .branch || (menu.remote != nil && !menu.sharesLocalPill) else { return MenuSections() }
        let name = MenuEntry(LocalizedStringResource("branch.menu.copyName", defaultValue: "Copy Name \(ref.pill.marked)", bundle: .module)) { [self] in copyName(of: ref) }
        guard menu.place == .sidebar, let commit = menu.remote?.commit ?? menu.snapshot.refs.branch(ref)?.commit else { return MenuSections(copy: [name]) }
        return MenuSections(copy: [name, sha(commit)])
    }

    func sections(for worktree: Worktree, isShown _: Bool) -> MenuSections {
        guard !worktree.isPrunable else { return MenuSections() }
        let path = worktree.path.string
        return MenuSections(copy: [MenuEntry(LocalizedStringResource("worktree.menu.copyPath", defaultValue: "Copy Path", bundle: .module)) { [self] in copyPaths([path]) }])
    }

    func otherRef(_ name: String) -> MenuSections {
        MenuSections(copy: [MenuEntry(LocalizedStringResource("branch.menu.copyName", defaultValue: "Copy Name \(name)", bundle: .module)) { [self] in copy(name, toast: Self.copied(Pill(text: name, kind: .branch))) }])
    }

    func sections(for name: Ref, commit _: ObjectName?, state _: RepositoryState) -> MenuSections {
        MenuSections(copy: [copyTag(name)])
    }

    func copyTag(_ name: Ref) -> MenuEntry {
        MenuEntry(LocalizedStringResource("tag.action.copyName", defaultValue: "Copy Tag", bundle: .module)) { [self] in copyName(of: name) }
    }

    func sections(for id: ObjectName, state _: RepositoryState) -> MenuSections {
        MenuSections(copy: [sha(id)])
    }

    // MARK: Toasts

    /// The toast for one copied name, SHA or path.
    static func copied(_ pill: Pill) -> RefString {
        RefString(LocalizedStringResource("common.copied.item", defaultValue: "Copied \(pill)", bundle: .module, comment: "Toast after copying a name, SHA or path, shown as a pill"))
    }

    /// The toast for a copied link to a commit's or branch's page.
    static func copiedLink(to pill: Pill) -> RefString {
        RefString(LocalizedStringResource("common.copied.link", defaultValue: "Copied link to \(pill)", bundle: .module))
    }

    private func copySHA(_ sha: ObjectName) {
        copy(sha.rawValue, toast: Self.copied(sha.pill))
    }

    private func copyName(of ref: Ref) {
        copy(ref.shortName, toast: Self.copied(ref.pill))
    }

    private func copyPaths(_ paths: [String]) {
        let toast = paths.count == 1 ? Self.copied(.path(paths[0])) : RefString(LocalizedStringResource("common.copied.paths", defaultValue: "Copied \(paths.count) paths", bundle: .module))
        copy(paths.joined(separator: "\n"), toast: toast)
    }
}

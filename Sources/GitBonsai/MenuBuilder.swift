import Foundation
import GitEngine

/// What a context menu is about.
enum MenuSubject {
    /// A local or remote branch.
    case branch(Ref)
    case tag(Ref)
    case worktree(WorktreeInfo, isCurrent: Bool)
    case stash(ObjectName)
    case remote(Remote)
    /// A commit of the history.
    case commit(ObjectName)
}

/// The toolbar's split buttons that open a menu.
enum ToolbarMenu {
    case fetch, pull, push, stash
}

/// Assembles every context menu of the sidebar, its Tags and Stashes lists, the history and the file lists, and the menus of the toolbar's split buttons, as data from what each subject's actions offer.
/// A history menu zips a ref section with the commit section, so a combined menu orders its entries by meaning: go there, sync, integrate with the current branch, remove, create, change, copy.
/// A pill's menu zips its ref section with the commit section. A row's menu does the same when the commit has a single branch pill; with several pills each pill becomes a submenu at the top, and the commit section follows.
/// A worktree's pill zips the worktree's menu (Remove… among it) with the commit section; a branch checked out in another worktree leads with that worktree's menu as a submenu.
/// The commit section alone offers Copy SHA; ref sections add only Copy name.
@MainActor
final class MenuBuilder {
    private let viewModel: GraphViewModel
    private let pasteboard: Pasteboard
    private let checkout: CheckoutUseCase
    private let commitActions: CommitActions
    private let branches: BranchActions
    private let tags: TagActions
    private let fastForward: FastForwardUseCase
    private let stashes: StashActions
    private let worktrees: WorktreeActions
    private let remotes: RemoteActions
    private let fetch: FetchUseCase
    private let pull: PullUseCase
    private let push: PushUseCase
    private let files: FileActions
    private let staging: StagingUseCase
    /// The merge, rebase, cherry-pick or revert git is in the middle of; entries that move HEAD wait for it.
    var operation: (() -> OperationProgress.Kind?)?

    init(context: RepositoryContext, checkout: CheckoutUseCase, commitActions: CommitActions, branches: BranchActions, tags: TagActions, fastForward: FastForwardUseCase, stashes: StashActions, worktrees: WorktreeActions, remotes: RemoteActions, fetch: FetchUseCase, pull: PullUseCase, push: PushUseCase, files: FileActions, staging: StagingUseCase) {
        viewModel = context.model
        pasteboard = context.app.pasteboard
        self.checkout = checkout
        self.commitActions = commitActions
        self.branches = branches
        self.tags = tags
        self.fastForward = fastForward
        self.stashes = stashes
        self.worktrees = worktrees
        self.remotes = remotes
        self.fetch = fetch
        self.pull = pull
        self.push = push
        self.files = files
        self.staging = staging
    }

    // MARK: Menus

    /// The menu of a subject where it is shown, as groups of entries; empty groups are left out when the menu is made.
    func menu(for subject: MenuSubject, in context: MenuContext) -> [[MenuEntry]] {
        guardingHead(unguardedMenu(for: subject, in: context))
    }

    /// Entries that move HEAD or rewrite history are disabled while git is in the middle of an operation.
    private func guardingHead(_ groups: [[MenuEntry]]) -> [[MenuEntry]] {
        MenuEntry.blockingHeadMoves(groups, because: CommandRules.movingHead(operation: operation?())?.reason.text)
    }

    private func unguardedMenu(for subject: MenuSubject, in context: MenuContext) -> [[MenuEntry]] {
        switch subject {
        case .branch(let ref): branchMenu(ref, in: context)
        case .tag(let name): context == .sidebar ? tags.groups(for: name) : []
        case .worktree(let info, let isCurrent): worktrees.groups(for: info, isCurrent: isCurrent)
        case .remote(let name): remotes.groups(for: name)
        case .stash(let id): stashMenu(id, in: context)
        case .commit(let id): context == .sidebar ? [] : historyMenu(id)
        }
    }

    /// The menu of a history row: a stash row gets the stash menu, the working directory's row "Discard all Changes…", a commit row its refs and the commit section.
    func rowMenu(for id: ObjectName) -> [[MenuEntry]] {
        if kind(of: id) == .stash { return menu(for: .stash(id), in: .historyRow(refs: [])) }
        if kind(of: id) == .wip {
            var discard = MenuEntry(LocalizedStringResource("detail.workingDirectory.discardAll", defaultValue: "Discard all Changes…", bundle: .module, comment: "Tooltip of the trash in the working directory's title")) { [weak self] in self?.staging.discardAll(.everything) }
            discard.toolTip = "git restore --source=HEAD --staged --worktree -- :/"
            return [[discard]]
        }
        guard let commit = commit(id) else { return [] }
        return menu(for: .commit(id), in: .historyRow(refs: pills(of: commit).map(\.ref)))
    }

    /// The menu of one ref pill of a history row: the pill's ref section zipped with the commit section.
    func pillMenu(for id: ObjectName, ref: PillRef) -> [[MenuEntry]] {
        guard let commit = commit(id) else { return [] }
        return guardingHead(combined(refSections(ref, commit: commit), commit: commit, pills: pills(of: commit).map(\.ref), subject: ref))
    }

    /// The sidebar's branch menus add the create group of the branch's commit, as its pill in the history has it.
    private func branchMenu(_ ref: Ref, in context: MenuContext) -> [[MenuEntry]] {
        var sections = branches.sections(for: ref, in: context)
        if context == .sidebar {
            let create = commitActions.createEntries(at: ref)
            sections.create = Array(create.prefix(1)) + sections.create + create.dropFirst()
        }
        return sections.groups
    }

    private func historyMenu(_ id: ObjectName) -> [[MenuEntry]] {
        guard let commit = commit(id) else { return [] }
        let all = pills(of: commit).map(\.ref)
        let subjects = all.filter { !refSections($0, commit: commit).isEmpty }
        if subjects.count == 1, case .branch = subjects[0] {
            return combined(refSections(subjects[0], commit: commit), commit: commit, pills: all, subject: subjects[0])
        }
        let leading = MenuSections(refs: subjects.map { MenuEntry(Self.title(of: $0), submenu: refSections($0, commit: commit).groups) })
        return (leading + commitSections(commit, pills: all, subject: nil)).groups
    }

    private func combined(_ ref: MenuSections, commit: Commit, pills: [PillRef], subject: PillRef) -> [[MenuEntry]] {
        (ref + commitSections(commit, pills: pills, subject: subject)).groups
    }

    /// The same in the Stashes list and on the history's stash row.
    private func stashMenu(_ id: ObjectName, in context: MenuContext) -> [[MenuEntry]] {
        let groups = stashes.groups(for: id)
        return [groups.show, groups.takeBack, groups.drop, groups.create, [MenuEntry.copySHA(id, to: pasteboard)]]
    }

    /// The menu of a toolbar split button; its first enabled entry is what a click on the button's main part runs.
    func toolbarMenu(_ menu: ToolbarMenu) -> [[MenuEntry]] {
        switch menu {
        case .fetch: fetch.groups()
        case .pull: pull.groups()
        case .push: push.groups()
        case .stash: stashes.toolbarGroups()
        }
    }

    /// The menu of the files selected in a file list: index operations, external apps, copying, and what rewrites the files.
    func fileMenu(for selected: [FileRowView.Model]) -> [[MenuEntry]] {
        files.groups(for: selected)
    }

    /// The diff's options with their current states; `change` edits the options when an entry is chosen.
    /// Ignoring all whitespace and only its amount exclude each other.
    static func diffOptions(_ options: DiffOptions, change: @escaping @MainActor (_ edit: (inout DiffOptions) -> Void) -> Void) -> [[MenuEntry]] {
        func option(_ title: String, isOn: Bool, toolTip: String?, _ edit: @escaping (inout DiffOptions) -> Void) -> MenuEntry {
            var entry = MenuEntry(RefString(verbatim: title)) { change(edit) }
            entry.isChecked = isOn
            entry.toolTip = toolTip
            return entry
        }
        let invisibles = option(String(localized: "diff.options.invisibles", defaultValue: "Show invisible characters", bundle: .module, comment: "Diff option: mark tabs, trailing spaces, line endings and characters without a glyph"), isOn: options.showsInvisibles, toolTip: nil) { $0.showsInvisibles.toggle() }
        let words = option(String(localized: "diff.options.wordDiff", defaultValue: "Word diff", bundle: .module, comment: "Diff option: mark changed words within a line instead of whole lines"), isOn: options.wordDiff, toolTip: "git diff --word-diff") { $0.wordDiff.toggle() }
        let ignoreAll = option(String(localized: "diff.options.ignoreWhitespace", defaultValue: "Ignore whitespace", bundle: .module, comment: "Diff option: leave out every whitespace difference, git diff -w"), isOn: options.whitespace.ignoring == .all, toolTip: "git diff -w --ignore-cr-at-eol") { $0.whitespace.ignoring = $0.whitespace.ignoring == .all ? .nothing : .all }
        let ignoreAmount = option(String(localized: "diff.options.ignoreWhitespaceAmount", defaultValue: "Ignore whitespace changes", bundle: .module, comment: "Diff option: leave out changes in the amount of whitespace but not whitespace where there was none, git diff -b"), isOn: options.whitespace.ignoring == .changes, toolTip: "git diff -b --ignore-cr-at-eol") { $0.whitespace.ignoring = $0.whitespace.ignoring == .changes ? .nothing : .changes }
        let blankLines = option(String(localized: "diff.options.ignoreBlankLines", defaultValue: "Ignore blank lines", bundle: .module, comment: "Diff option: leave out added or removed empty lines, git diff --ignore-blank-lines"), isOn: options.whitespace.ignoresBlankLines, toolTip: "git diff --ignore-blank-lines") { $0.whitespace.ignoresBlankLines.toggle() }
        return [[invisibles], [words], [ignoreAll, ignoreAmount, blankLines]]
    }

    // MARK: Sections

    /// A branch pill joins a local branch and its same-named remote branches: the local branch's entries fill the groups, each remote branch leads as a submenu titled with its pill.
    /// A pill with a single remote branch and no local one fills the groups with that remote branch's entries.
    private func refSections(_ ref: PillRef, commit: Commit) -> MenuSections {
        switch ref {
        case .branch(let name):
            let refs = viewModel.refsByCommit[commit.id] ?? []
            let local = refs.first { $0.kind == .branch && $0.shortName == name }
            let remotes = refs.filter { viewModel.refs.remoteTrackingBranch($0)?.branchOnRemote.shortName == name }
            if local == nil, remotes.count == 1, let remote = remotes.first { return branches.sections(for: remote, in: .historyPill) }
            let submenus = remotes.compactMap { remote -> MenuEntry? in
                let sections = branches.sections(for: remote, in: .historyPill)
                guard !sections.isEmpty else { return nil }
                return MenuEntry(RefString(marked: remote.pill.marked), submenu: sections.groups)
            }
            return MenuSections(refs: worktreeSubmenu(of: local) + submenus) + (local.map { branches.sections(for: $0, in: .historyPill) } ?? MenuSections())
        case .tag(let name):
            return tags.localTagSections(.tag(name), commit: commit.id, checkout: false)
        case .detachedHead:
            // HEAD is the commit itself; the commit section has everything it offers.
            return MenuSections()
        case .worktree(let path):
            guard let info = viewModel.worktrees.first(where: { $0.worktree.path == path }) else { return MenuSections() }
            var sections = worktrees.sections(for: info, isCurrent: isShown(info), switching: false, naming: true)
            if !info.worktree.isPrunable { sections.goThere.insert(worktrees.switchEntry(to: info.worktree).movingHead, at: 0) }
            return sections
        case .other(let name):
            return MenuSections(copy: [MenuEntry(LocalizedStringResource("branch.menu.copyName", defaultValue: "Copy \(name)", bundle: .module)) { [pasteboard] in pasteboard.copy(name) }])
        }
    }

    /// A branch checked out in another worktree leads with that worktree's menu as a submenu titled with its pill; the branch's own section already switches there.
    private func worktreeSubmenu(of local: Ref?) -> [MenuEntry] {
        guard let local, let worktree = viewModel.branchesInOtherWorktrees[local], let info = viewModel.worktrees.first(where: { $0.worktree.path == worktree.path }) else { return [] }
        let sections = worktrees.sections(for: info, isCurrent: isShown(info), switching: false)
        return [MenuEntry(RefString(marked: Pill.worktree((worktree.path as NSString).lastPathComponent).marked), submenu: [sections.goThere, sections.remove, sections.change])]
    }

    private func isShown(_ info: WorktreeInfo) -> Bool {
        info.worktree.path == viewModel.listedWorktree?.path
    }

    /// The fast-forward to the commit itself only shows where no branch pill already offers it by name.
    /// Create Worktree… preselects the menu's local branch (`subject`) when it can have a worktree; otherwise it starts from the commit.
    private func commitSections(_ commit: Commit, pills: [PillRef], subject: PillRef?) -> MenuSections {
        let named = pills.contains { if case .branch = $0 { true } else { false } }
        let moveHere = named ? nil : fastForward.entry(to: .commit(commit.id))?.movingHead
        var worktreeForBranch: (() -> Void)?
        if case .branch(let name) = subject, let local = viewModel.refsByCommit[commit.id]?.first(where: { $0.kind == .branch && $0.shortName == name }), branches.canCreateWorktree(for: local) {
            worktreeForBranch = { [weak branches] in branches?.createWorktree(for: local) }
        }
        var sections = commitActions.sections(for: commit, moveHere: moveHere, worktreeForBranch: worktreeForBranch)
        if let detached = checkout.detachedEntry(for: commit) { sections.goThere.append(detached.movingHead) }
        if let squash = commitActions.squash.entry(for: commit) { sections.change.append(squash.movingHead) }
        return sections
    }

    // MARK: Parts

    /// The loaded commit with this ID, nil for a stash, the working directory or a commit no longer in the history.
    private func commit(_ id: ObjectName) -> Commit? {
        guard let row = viewModel.rowIndex(of: id), viewModel.kinds[row] == .commit || viewModel.kinds[row] == .merge else { return nil }
        return viewModel.commits[row]
    }

    private func kind(of id: ObjectName) -> GraphViewModel.RowKind? {
        viewModel.rowIndex(of: id).map { viewModel.kinds[$0] }
    }

    private func pills(of commit: Commit) -> [PillModel] {
        HistoryRowModel.pills(for: viewModel.refsByCommit[commit.id] ?? [], in: viewModel.refs, checkedOut: viewModel.currentBranch, in: viewModel.listedWorktree, branchesElsewhere: viewModel.branchesInOtherWorktrees, detachedHead: viewModel.currentBranch == nil && viewModel.headSHA == commit.id, detachedWorktrees: viewModel.detachedWorktreesByCommit[commit.id] ?? [])
    }

    private static func title(of ref: PillRef) -> RefString {
        switch ref {
        case .branch(let name): RefString(marked: Ref.localBranch(name).pill.marked)
        case .tag(let name): RefString(marked: Ref.tag(name).pill.marked)
        case .detachedHead: RefString(verbatim: "HEAD")
        case .worktree(let path): RefString(marked: Pill.worktree((path as NSString).lastPathComponent).marked)
        case .other(let name): RefString(verbatim: name)
        }
    }
}

enum RefMenus {
    /// The ref as a pill inside a menu title.
    static func pillName(of ref: Ref) -> String {
        ref.pill.marked
    }
}

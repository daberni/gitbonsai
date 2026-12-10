import GitBonsaiCore
import Foundation
import GitEngine

/// One entry of a context menu as data: what it says, whether and why it is disabled, and what it runs or opens. `MenuAdapter` turns entries into `NSMenuItem`s; tests read them directly.
struct MenuEntry {
    enum Content {
        case action(@MainActor () -> Void)
        case submenu([[MenuEntry]])
        /// A disabled line that names what the menu is about.
        case header
        /// A menu bar entry that runs the command of that id; the menu bar enables it from the tab's commands.
        case command(String)
        /// A menu bar entry AppKit implements, sent along the responder chain.
        case selector(Selector)
        /// A menu bar entry AppKit or the window fills: Open Recent, Services, the command bar.
        case system(SystemEntry)
    }

    enum SystemEntry: Equatable {
        case recent, services, commandBar
    }

    var title: RefString
    /// Shown after the title as a pill, such as "Default".
    var marker: String?
    var toolTip: String?
    /// Why the entry cannot run now; a disabled entry shows it as its tooltip.
    var disabledReason: String?
    var shortcut: CommandShortcut?
    /// Shows a checkmark, as an option that is on.
    var isChecked = false
    /// Replaces the entry before it while ⌥ is held, as "Copy full path" for "Copy path".
    var isOptionAlternate = false
    /// The entry moves HEAD or rewrites history, so it waits while git is in the middle of a merge, rebase, cherry-pick or revert; see `CommandRules.movingHead`.
    var movesHead = false
    var content: Content

    init(_ title: LocalizedStringResource, action: @escaping @MainActor () -> Void) {
        self.init(RefString(title), action: action)
    }

    init(_ title: RefString, action: @escaping @MainActor () -> Void) {
        self.title = title
        content = .action(action)
    }

    init(_ title: RefString, submenu groups: [[MenuEntry]]) {
        self.title = title
        content = .submenu(groups)
    }

    init(_ title: LocalizedStringResource, submenu groups: [[MenuEntry]]) {
        self.init(RefString(title), submenu: groups)
    }

    init(_ title: RefString, content: Content) {
        self.title = title
        self.content = content
    }

    static func header(_ title: LocalizedStringResource) -> MenuEntry {
        var entry = MenuEntry(RefString(title), submenu: [])
        entry.content = .header
        return entry
    }

    /// An entry that shows why it cannot run, or runs `action` when `reason` is nil.
    static func action(_ title: LocalizedStringResource, disabledBecause reason: String?, action: @escaping @MainActor () -> Void) -> MenuEntry {
        var entry = MenuEntry(title, action: action)
        entry.disabledReason = reason
        return entry
    }

    var isEnabled: Bool {
        if case .header = content { return false }
        return disabledReason == nil
    }

    /// The title as a person reads it, without the pills' marks; what tests match entries by.
    var plainTitle: String { title.plain }

    /// The same entry, marked as one that moves HEAD or rewrites history.
    var movingHead: MenuEntry {
        var entry = self
        entry.movesHead = true
        return entry
    }

    /// Disables every entry that moves HEAD, in submenus too, with `reason` as its tooltip.
    static func blockingHeadMoves(_ groups: [[MenuEntry]], because reason: String?) -> [[MenuEntry]] {
        guard let reason else { return groups }
        return groups.map { group in
            group.map { entry in
                var entry = entry
                if case .submenu(let inner) = entry.content { entry.content = .submenu(blockingHeadMoves(inner, because: reason)) }
                if entry.movesHead, entry.disabledReason == nil { entry.disabledReason = reason }
                return entry
            }
        }
    }

    var submenu: [[MenuEntry]]? {
        if case .submenu(let groups) = content { groups } else { nil }
    }
}

/// Where a context menu opens. It decides what a subject's menu leaves to its neighbours: in the history the commit section offers Copy SHA, Create Worktree… and the detached checkout.
enum MenuContext: Equatable {
    case sidebar
    /// The menu of one ref pill of a history row.
    case historyPill

    var isHistory: Bool { self != .sidebar }
}

@MainActor
protocol BranchMenuContributing {
    func sections(for menu: BranchMenuContext) -> MenuSections
}

@MainActor
struct BranchMenuContext {
    let ref: Ref
    let place: MenuContext
    let state: RepositoryState
    var snapshot: RepositorySnapshot { state.snapshot }
    let remote: RemoteTrackingBranch?
    /// The local branch already supplies shared actions on this history pill.
    let sharesLocalPill: Bool
    /// Merge and rebase share the same history reachability check.
    let integrationTarget: Ref?

    init(ref: Ref, place: MenuContext, state: RepositoryState) {
        self.ref = ref
        self.place = place
        self.state = state
        remote = ref.kind == .branch ? nil : state.snapshot.refs.remoteTrackingBranch(ref)
        sharesLocalPill = place.isHistory && remote.map(state.snapshot.hasLocalCounterpart(of:)) == true
        let offersIntegration = ref.kind == .branch ? !state.isCheckedOut(ref) : remote != nil && !sharesLocalPill
        integrationTarget = offersIntegration ? state.branchIntegrationTarget(for: ref) : nil
    }
}

enum WorktreeMenuPlace {
    case sidebar
    /// The worktree shares a menu with a commit, so Remove names the worktree explicitly.
    case historyPill
    /// The enclosing branch menu already offers the switch.
    case branchSubmenu
}

@MainActor
protocol TagMenuContributing {
    func sections(for name: Ref, commit: ObjectName?, state: RepositoryState) -> MenuSections
}

@MainActor
protocol WorktreeMenuContributing {
    func sections(for worktree: Worktree, isShown: Bool, in place: WorktreeMenuPlace) -> MenuSections
}

@MainActor
protocol StashMenuContributing {
    func sections(for id: ObjectName, state: RepositoryState) -> MenuSections
}

@MainActor
protocol CommitMenuContributing {
    func sections(for row: CommitMenuContext, subject: PillRef?) -> MenuSections
}

/// A commit row of the history a commit menu is built for.
@MainActor
struct CommitMenuContext {
    let commit: Commit
    let pills: [PillRef]
    let state: RepositoryState
    var snapshot: RepositorySnapshot { state.snapshot }
    let isHead: Bool
    let isReachableFromHead: Bool

    func branches(named name: String) -> (local: Ref?, remotes: [Ref]) {
        let refs = snapshot.refsByCommit[commit.id] ?? []
        let local = refs.first { $0.kind == .branch && $0.shortName == name }
        let remotes = refs.filter { snapshot.refs.remoteTrackingBranch($0)?.branchOnRemote.shortName == name }
        return (local, remotes)
    }
}

/// The groups every ref and commit menu shares, in the order they show. Ref and commit sections fill the same groups, so a combined menu zips them by meaning instead of stacking one section above the other.
struct MenuSections {
    /// Other refs of the row, each as a pill submenu; they lead the menu.
    var refs: [MenuEntry] = []
    /// Checkout, Switch to Worktree, Checkout Commit (detached).
    var goThere: [MenuEntry] = []
    /// Pull, Push, Push Tag.
    var sync: [MenuEntry] = []
    /// Moves or changes the current branch: Fast-Forward, Merge, Rebase, Cherry-Pick, Reset, Revert.
    var integrate: [MenuEntry] = []
    /// Delete, Delete Branches…, Drop Commit.
    var remove: [MenuEntry] = []
    /// Branch, Worktree, Tag.
    var create: [MenuEntry] = []
    /// Rename, Upstream, Edit Message, Move up/down.
    var change: [MenuEntry] = []
    /// Compare with Working Directory, Copy name, Copy SHA, Save Patch.
    var copy: [MenuEntry] = []

    var groups: [[MenuEntry]] { [refs, goThere, sync, integrate, remove, create, change, copy] }

    var isEmpty: Bool { groups.allSatisfy(\.isEmpty) }

    static func + (lhs: MenuSections, rhs: MenuSections) -> MenuSections {
        MenuSections(refs: lhs.refs + rhs.refs, goThere: lhs.goThere + rhs.goThere, sync: lhs.sync + rhs.sync, integrate: lhs.integrate + rhs.integrate, remove: lhs.remove + rhs.remove, create: lhs.create + rhs.create, change: lhs.change + rhs.change, copy: lhs.copy + rhs.copy)
    }
}

import GitBonsaiCore
import System
import AppKit
import GitEngine
import Hosting

/// Lists that open from a sidebar row in a popover instead of in the tree.
enum SidebarPanel: String {
    case tags, stashes

    var target: String { "panel:" + rawValue }

    init?(target: String) {
        guard target.hasPrefix("panel:") else { return nil }
        self.init(rawValue: String(target.dropFirst("panel:".count)))
    }
}

/// What a section header shows before its title: a glyph, or for a remote its owner's picture.
enum SidebarIcon {
    case glyph(Glyph)
    case owner(OwnerAvatar)
}

/// One line of the sidebar.
enum SidebarItem {
    /// `fetch` is set on a remote's header: when it was fetched, whether a fetch runs and why the last one failed.
    case header(key: String, title: String, count: Int, icon: SidebarIcon, plus: Bool, fetch: RemoteFetchStates.State? = nil)
    case worktree(WorktreeInfo, isCurrent: Bool)
    case row(SidebarRow)

    /// What the row's context menu acts on, if it has one.
    var menuSubject: SidebarMenuSubject? {
        switch self {
        case .worktree(let info, let isCurrent): .worktree(info, isCurrent: isCurrent)
        case .row(let row): row.ref.map(SidebarMenuSubject.branch)
        case .header(let key, _, _, _, _, _): key.hasPrefix(Self.remotePrefix) ? .remote(Remote(String(key.dropFirst(Self.remotePrefix.count)))) : nil
        }
    }

    /// Section keys of remotes start with this, followed by the remote's name.
    static let remotePrefix = "remote:"
    /// The target of the "Add Remote…" row.
    static let addRemoteTarget = "action:addRemote"
}

/// A line of the sidebar other than a header or worktree: a branch, a folder of branches, or an entry that opens something.
struct SidebarRow {
    var text: String
    /// The count or other value right of the text; a folder shows its count only while collapsed.
    var value: String = ""
    /// Commits a local branch has that its upstream lacks, and the reverse; drawn as badges in the value column, nothing at 0.
    var ahead = 0
    var behind = 0
    /// Drawn in the first column, as the plus of "Add Remote…".
    var expander: Glyph?
    var icon: Glyph?
    /// The glyph in the status slot at the right edge, with its colour.
    var slot: Glyph?
    var slotColor: NSColor?
    var indent: CGFloat = 0
    var strong = false
    var isCheckedOut = false
    /// The worktree that has the branch checked out, drawn left of the name where the Worktrees section draws its glyphs.
    var worktreeGlyph: Glyph?
    /// Shown as its state's glyph in the status slot, or left of the value when the slot holds the checked-out mark.
    var pullRequest: PullRequest?
    /// Faint, for an entry that adds something.
    var ghost = false
    /// What a click selects or opens: a commit, a panel or a folder.
    var target: String?
    /// The worktree that has this branch checked out, if another one.
    var linkedWorktree: FilePath?
    /// What a double click checks out.
    var checkout: CheckoutTarget?
    /// Set on branch rows; their context menu acts on it.
    var ref: Ref?
}

/// The thing a sidebar context menu acts on.
enum SidebarMenuSubject {
    case branch(Ref)
    case worktree(WorktreeInfo, isCurrent: Bool)
    /// A remote's header.
    case remote(Remote)
}

/// One item of the sidebar's outline. A class, because `NSOutlineView` tells items apart by identity.
final class SidebarNode {
    private(set) var item: SidebarItem
    /// Stable across reloads: the outline finds the selected row again by it, and a reload keeps the node with it.
    let id: String
    /// The key in `OutlineState` for sections and folders; nil for rows that do not expand.
    let expansionKey: String?
    private(set) var children: [SidebarNode]

    init(_ item: SidebarItem, id: String, expansionKey: String? = nil, children: [SidebarNode] = []) {
        self.item = item
        self.id = id
        self.expansionKey = expansionKey
        self.children = children
    }

    var isExpandable: Bool { expansionKey != nil }

    /// Every node of `nodes` and below, by id.
    static func index(_ nodes: [SidebarNode]) -> [String: SidebarNode] {
        var result: [String: SidebarNode] = [:]
        func add(_ node: SidebarNode) {
            result[node.id] = node
            node.children.forEach(add)
        }
        nodes.forEach(add)
        return result
    }

    /// The node `previous` holds with this id, now with this content; the outline tells items apart by identity, so a kept node keeps its expansion and the scroll position stays.
    func reusing(_ previous: [String: SidebarNode]) -> SidebarNode {
        let children = children.map { $0.reusing(previous) }
        guard let kept = previous[id], kept.expansionKey == expansionKey else {
            self.children = children
            return self
        }
        kept.item = item
        kept.children = children
        return kept
    }
}

/// Turns the view model into the sidebar's tree and remembers which sections and folders are collapsed.
@MainActor
struct SidebarOutline {
    /// A remote with more branches than this starts collapsed, even the first one.
    static let expandedRemoteLimit = 40

    /// Stored per repository by `SessionStore`, so it survives a relaunch.
    private(set) var state: OutlineState

    init(state: OutlineState = OutlineState()) {
        self.state = state
    }

    func isCollapsed(_ key: String) -> Bool { state.collapsed.contains(key) }

    /// Returns whether anything changed.
    @discardableResult
    mutating func setCollapsed(_ key: String, _ collapsed: Bool) -> Bool {
        collapsed ? state.collapsed.insert(key).inserted : state.collapsed.remove(key) != nil
    }

    /// The whole tree, collapsed parts included; the outline view asks only for the children of expanded items.
    mutating func nodes(from content: SidebarContent) -> [SidebarNode] {
        var result: [SidebarNode] = []

        func section(_ key: String, title: String, count: Int, icon: SidebarIcon, plus: Bool = false, fetch: RemoteFetchStates.State? = nil, startCollapsed: Bool = false, children: [SidebarNode]) -> SidebarNode {
            // A section seen before keeps the user's choice; only a new one takes its default.
            if state.known.insert(key).inserted, startCollapsed { state.collapsed.insert(key) }
            return SidebarNode(.header(key: key, title: title, count: count, icon: icon, plus: plus, fetch: fetch), id: "section:" + key, expansionKey: key, children: children)
        }
        /// Branches grouped into folders by their first path segment; folders and branches sorted together by name.
        func branches(_ refs: [Ref], display: (Ref) -> String, section key: String) -> [SidebarNode] {
            func leaf(_ name: String, _ ref: Ref, indent: CGFloat) -> SidebarNode {
                let isHead = ref == content.checkedOut
                let linked = isHead ? nil : content.worktreesByBranch[ref]
                let branch = content.refs.branch(ref)
                let slot: Glyph? = isHead ? .check : nil
                let checkout: CheckoutTarget? = if ref.kind == .branch { .localBranch(ref) } else if let remote = content.refs.remoteTrackingBranch(ref) { .remoteBranch(remote: remote.remote, branch: remote.branchOnRemote) } else { nil }
                let row = SidebarRow(text: name, ahead: branch?.ahead ?? 0, behind: branch?.behind ?? 0, slot: slot, slotColor: isHead ? Theme.moss : nil, indent: indent, strong: isHead, isCheckedOut: isHead, worktreeGlyph: linked.map(Glyph.worktree), pullRequest: content.pullRequests[ref], target: content.refs.commit(of: ref)?.rawValue, linkedWorktree: linked?.path, checkout: isHead ? nil : checkout, ref: ref)
                return SidebarNode(.row(row), id: "ref:" + ref.rawValue)
            }
            return BranchTree.entries(refs.map { (name: display($0), item: $0) }).map { entry in
                switch entry {
                case .branch(let name, let ref):
                    return leaf(name, ref, indent: 0)
                case .folder(let folder, let children):
                    let folderKey = key + "/" + folder
                    let row = SidebarRow(text: folder, value: "\(children.count)", icon: .chevronRight, target: "folder:" + folderKey)
                    return SidebarNode(.row(row), id: "folder:" + folderKey, expansionKey: folderKey, children: children.map { leaf($0.name, $0.item, indent: Theme.Sidebar.folderIndent) })
                }
            }
        }

        let worktrees = content.worktrees.map { info in
            var info = info
            info.branch = info.worktree.branch.flatMap(content.refs.branch)
            return SidebarNode(.worktree(info, isCurrent: info.worktree.path == content.currentWorktree), id: "worktree:" + info.worktree.path.string)
        }
        result.append(section("worktrees", title: String(localized: "sidebar.section.worktrees", defaultValue: "Worktrees", bundle: .module, comment: "Sidebar section."), count: content.worktrees.count, icon: .glyph(.bonsaiMain), plus: true, children: worktrees))

        let tags = content.refs.tags.count
        result.append(SidebarNode(.row(SidebarRow(text: String(localized: "sidebar.row.tags", defaultValue: "Tags", bundle: .module, comment: "Sidebar row that opens the tag list."), value: "\(tags)", icon: .tag, slot: .chevronRight, target: SidebarPanel.tags.target)), id: SidebarPanel.tags.target))

        let locals = content.refs.branches.map(\.ref)
        // The uncommitted changes of this worktree; a click selects their row in the history, or HEAD when there are none.
        let workingDirectory = SidebarNode(.row(SidebarRow(text: String(localized: "common.workingDirectory", defaultValue: "Working Directory", bundle: .module, comment: "Detail panel title for uncommitted changes"), value: "\(content.changes)", icon: .pencil, target: (content.changes > 0 ? HistoryRows.wipID : content.headSHA)?.rawValue)), id: "workingDirectory")
        let stashes = SidebarNode(.row(SidebarRow(text: String(localized: "sidebar.row.stashes", defaultValue: "Stashes", bundle: .module, comment: "Sidebar row that opens the stash list."), value: "\(content.stashes)", icon: .stashBowl, slot: .chevronRight, target: SidebarPanel.stashes.target)), id: SidebarPanel.stashes.target)
        result.append(section("local", title: String(localized: "sidebar.section.local", defaultValue: "Local", bundle: .module, comment: "Sidebar section of local branches."), count: locals.count, icon: .glyph(.laptop), plus: CommandRules.newBranch(head: content.headSHA) == nil, children: [workingDirectory, stashes] + branches(locals, display: { $0.shortName }, section: "local")))

        var remotes = Dictionary(uniqueKeysWithValues: content.remotes.map { ($0, [Ref]()) })
        for branch in content.refs.remoteTrackingBranches { remotes[branch.remote, default: []].append(branch.ref) }
        for (index, remote) in remotes.keys.sorted(by: { $0.name == "origin" ? true : $1.name == "origin" ? false : $0 < $1 }).enumerated() {
            let refs = remotes[remote]!
            let key = SidebarItem.remotePrefix + remote.name
            result.append(section(key, title: remote.name, count: refs.count, icon: content.remoteAvatars[remote].map(SidebarIcon.owner) ?? .glyph(.cloud), fetch: content.remoteFetch[remote] ?? RemoteFetchStates.State(), startCollapsed: index > 0 || refs.count > Self.expandedRemoteLimit, children: branches(refs, display: { String($0.shortName.dropFirst(remote.name.count + 1)) }, section: key)))
        }
        result.append(SidebarNode(.row(SidebarRow(text: String(localized: "sidebar.row.addRemote", defaultValue: "Add Remote…", bundle: .module), expander: .plus, ghost: true, target: SidebarItem.addRemoteTarget)), id: SidebarItem.addRemoteTarget))
        return result
    }

    /// Opens the section and the branch folder `target` is listed in; the keys follow `nodes(from:)`. Returns the id of the target's node, nil for tags and stashes, which live in their panels.
    @discardableResult
    mutating func expand(toShow target: RefJump.Target) -> String? {
        let section: String
        let branch: Ref?
        switch target.kind {
        case .localBranch:
            (section, branch) = ("local", target.ref)
        case .remoteBranch(let remote):
            (section, branch) = (SidebarItem.remotePrefix + remote.name, target.ref?.branch(on: remote))
        case .worktree(let path, _):
            setCollapsed("worktrees", false)
            return "worktree:" + path.string
        case .tag, .stash:
            return nil
        }
        setCollapsed(section, false)
        let display = branch?.shortName ?? target.name
        if let slash = display.firstIndex(of: "/") { setCollapsed(section + "/" + display[...slash], false) }
        return "ref:" + target.id
    }
}

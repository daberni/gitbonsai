import GitBonsaiCore
import System
import AppKit
import GitEngine

/// The repository sidebar: worktrees, tags, local branches with the working directory and stashes, and the remotes, as a view-based outline.
/// It keeps which sections and folders are collapsed per repository, and routes clicks, double clicks and keys to the tab.
final class SidebarView: NSView {
    private typealias M = Theme.Sidebar

    var onSelectCommit: ((ObjectName) -> Void)?
    var onCheckout: ((CheckoutTarget) -> Void)?
    /// Double click on a worktree other than the one shown.
    var onSwitchWorktree: ((WorktreeInfo) -> Void)?
    /// The Tags or Stashes row was clicked; `anchor` is the row's rectangle in `outlineView`, which a popover follows while the sidebar scrolls.
    var onOpenPanel: ((SidebarPanel, NSRect) -> Void)?
    /// The plus on the Local header.
    var onNewBranch: (() -> Void)?
    /// The plus on the Worktrees header.
    var onNewWorktree: (() -> Void)?
    var onAddRemote: (() -> Void)?
    /// The configured remotes, so that one without fetched branches still shows.
    /// The entries of a row's context menu.
    var menuItems: ((SidebarMenuSubject) -> [NSMenuItem])?

    /// Compares a branch with the default branch for its tooltip.
    var distanceFromDefaultBranch: ((Ref) async -> DefaultBranchDistance?)?
    private var hoveredBranch: Ref?
    private var distanceTask: Task<Void, Never>?

    let outlineView = SidebarOutlineView()
    let scrollView = NSScrollView()
    private(set) var roots: [SidebarNode] = []
    private(set) var outline = SidebarOutline()
    /// The repository whose collapsed sections `outline` holds; another one restores its own.
    private var outlinePath: FilePath?
    /// Remembers which groups are open, per repository.
    private let sessions: SessionStore
    private(set) var model: SidebarModel?
    /// Set while `reload` and `reveal` restore the selection, which the history must not follow.
    private(set) var isRestoring = false
    private lazy var pointer: ListHover = {
        let hover = ListHover(view: outlineView)
        hover.onChange = { [weak self] _ in self?.updateHover() }
        return hover
    }()
    /// The row whose context menu is open; it keeps the hover wash until the menu closes.
    var menuRow = -1
    /// The item the user collapses; the outline also reports its open descendants as collapsed, which must stay open in the stored state.
    var collapsingItem: SidebarNode?

    init(sessions: SessionStore) {
        self.sessions = sessions
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("sidebar"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .plain
        outlineView.rowSizeStyle = .custom
        outlineView.intercellSpacing = .zero
        outlineView.indentationPerLevel = 0
        outlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outlineView.backgroundColor = .clear
        outlineView.focusRingType = .none
        outlineView.allowsEmptySelection = true
        outlineView.autosaveExpandedItems = false
        outlineView.setAccessibilityLabel(String(localized: "sidebar.accessibility.label", defaultValue: "Sidebar", bundle: .module, comment: "VoiceOver name of the repository sidebar."))
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(clicked)
        outlineView.doubleAction = #selector(doubleClicked)
        outlineView.onActivate = { [weak self] row, primary in self?.activate(row: row, primary: primary) }
        outlineView.onShowMenu = { [weak self] row in self?.showMenu(forRow: row) }
        outlineView.menuForRow = { [weak self] row in self?.contextMenu(forRow: row) }

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: Theme.Space.s, right: 0)
        scrollView.autoresizingMask = [.width, .height]
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pointer.attach()
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
    }

    func node(atRow row: Int) -> SidebarNode? {
        row >= 0 ? outlineView.item(atRow: row) as? SidebarNode : nil
    }

    func row(of id: String) -> Int? {
        (0..<outlineView.numberOfRows).first { node(atRow: $0)?.id == id }
    }

    // MARK: Loading

    func reload(from model: SidebarModel) {
        self.model = model
        let path = model.worktreePath
        if path != outlinePath {
            outlinePath = path
            outline = SidebarOutline(state: sessions.sidebarState(for: path) ?? OutlineState())
        }
        let selectedID = node(atRow: outlineView.selectedRow)?.id
        let previous = SidebarNode.index(roots)
        roots = outline.nodes(from: model.content).map { $0.reusing(previous) }
        whileRestoring {
            outlineView.reloadData()
            applyExpansion(below: nil)
            if let selectedID, let row = row(of: selectedID) {
                outlineView.selectRowIndexes([row], byExtendingSelection: false)
            }
        }
        // The reload cleared the tooltips, and the branches may have moved.
        hoveredBranch = nil
        updateHover()
    }

    /// Opens and closes the sections and folders below `parent` as the stored state has them; kept nodes may come from another worktree's state.
    private func applyExpansion(below parent: SidebarNode?) {
        for node in parent?.children ?? roots {
            guard let key = node.expansionKey else { continue }
            if outline.isCollapsed(key) {
                if outlineView.isItemExpanded(node) { outlineView.collapseItem(node) }
            } else if outlineView.isItemExpanded(node) {
                applyExpansion(below: node)
            } else {
                outlineView.expandItem(node)
            }
        }
    }

    /// Collapses or expands a section or folder; the outline's notifications remember it for the next launch.
    func toggle(_ node: SidebarNode) {
        guard node.isExpandable else { return }
        if outlineView.isItemExpanded(node) { outlineView.collapseItem(node) } else { outlineView.expandItem(node) }
    }

    func expansionChanged(_ notification: Notification, collapsed: Bool) {
        guard let node = notification.userInfo?["NSObject"] as? SidebarNode else { return }
        let row = outlineView.row(forItem: node)
        if row >= 0 { (outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView)?.isExpanded = !collapsed }
        if collapsed {
            guard collapsingItem === node else { return }
            collapsingItem = nil
        } else {
            applyExpansion(below: node)
        }
        // Expanding what the stored state has open changes nothing in it, so nothing is saved then.
        guard let key = node.expansionKey, outline.setCollapsed(key, collapsed), let outlinePath else { return }
        sessions.saveSidebarState(outline.state, for: outlinePath)
    }

    private func whileRestoring(_ restore: () -> Void) {
        isRestoring = true
        defer { isRestoring = false }
        restore()
    }

    // MARK: Reveal

    /// Expands the section and folder that hold the target, selects its row and scrolls it into view. Tags and stashes live in their panels, not in the tree, so nothing happens for them.
    func reveal(_ target: RefJump.Target) {
        guard let model, let id = outline.expand(toShow: target) else { return }
        if let outlinePath { sessions.saveSidebarState(outline.state, for: outlinePath) }
        reload(from: model)
        guard let row = row(of: id) else { return }
        whileRestoring { outlineView.selectRowIndexes([row], byExtendingSelection: false) }
        outlineView.scrollRowToVisible(row)
    }

    // MARK: Actions

    @objc private func clicked() {
        activate(row: outlineView.clickedRow, primary: true)
    }

    @objc private func doubleClicked() {
        guard let node = node(atRow: outlineView.clickedRow) else { return }
        performSecondary(node)
    }

    /// A click or space does the row's own thing; a double click or ⏎ goes there: checks out, switches worktree. ⏎ on a row without such an action does what a click does.
    private func activate(row: Int, primary: Bool) {
        guard let node = node(atRow: row) else { return }
        if primary || !performSecondary(node) { performPrimary(node, row: row) }
    }

    private func performPrimary(_ node: SidebarNode, row: Int) {
        switch node.item {
        case .header:
            toggle(node)
        case .worktree(let info, _):
            // Same as a branch row: one click shows where it stands in the history, a double click goes there.
            if let head = info.worktree.headSHA { onSelectCommit?(head) }
        case .row(let entry):
            guard let target = entry.target else { break }
            if target == SidebarItem.addRemoteTarget {
                onAddRemote?()
            } else if let panel = SidebarPanel(target: target) {
                onOpenPanel?(panel, anchor(ofRow: row))
            } else if node.isExpandable {
                toggle(node)
            } else {
                onSelectCommit?(ObjectName(target))
            }
        }
    }

    @discardableResult
    private func performSecondary(_ node: SidebarNode) -> Bool {
        switch node.item {
        case .worktree(let info, let isCurrent):
            guard !isCurrent, !info.worktree.isPrunable, !info.worktree.isBare else { return false }
            onSwitchWorktree?(info)
            return true
        case .row(let row):
            guard let checkout = row.checkout else { return false }
            onCheckout?(checkout)
            return true
        case .header:
            return false
        }
    }

    /// The row's background in the outline's coordinates, where a popover points.
    private func anchor(ofRow row: Int) -> NSRect {
        let rect = outlineView.rect(ofRow: row)
        return NSRect(x: M.rowInset, y: rect.minY, width: outlineView.contentWidth - 2 * M.rowInset, height: rect.height)
    }

    @objc func plusClicked(_ sender: NSButton) {
        let row = outlineView.row(for: sender)
        guard case .header(let key, _, _, _, _, _) = node(atRow: row)?.item else { return }
        if key == "local" { onNewBranch?() } else if key == "worktrees" { onNewWorktree?() }
    }

    // MARK: Menus

    private func menuEntries(forRow row: Int) -> [NSMenuItem] {
        guard let subject = node(atRow: row)?.item.menuSubject else { return [] }
        return menuItems?(subject) ?? []
    }

    /// The row's menu, which marks the row while it is open.
    private func contextMenu(forRow row: Int) -> NSMenu? {
        let entries = menuEntries(forRow: row)
        guard !entries.isEmpty else { return nil }
        let menu = NSMenu()
        entries.forEach(menu.addItem)
        menu.delegate = self
        menuRow = row
        updateHover()
        return menu
    }

    /// Opens the row's menu below the row, for ⌃⏎ and VoiceOver.
    private func showMenu(forRow row: Int) {
        guard let menu = contextMenu(forRow: row) else { return }
        let rect = outlineView.rect(ofRow: row)
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX + M.rowInset, y: rect.maxY), in: outlineView)
    }

    // MARK: Hover

    /// The row under the pointer, also while the sidebar scrolls under a still pointer; -1 for none.
    var hoveredRow: Int {
        pointer.point.map { outlineView.row(at: $0) } ?? -1
    }

    /// The worktree the hovered branch is checked out in.
    var hoveredWorktreePath: FilePath? {
        guard case .row(let row) = node(atRow: hoveredRow)?.item else { return nil }
        return row.linkedWorktree
    }

    /// Counts for the hovered branch only, once the pointer rests on it, and adds the result to its row's tooltip.
    private func updateDistanceToolTip() {
        let node = node(atRow: hoveredRow)
        let branch: Ref? = if case .row(let row) = node?.item { row.ref } else { nil }
        guard branch != hoveredBranch else { return }
        hoveredBranch = branch
        distanceTask?.cancel()
        guard let node, let branch, let distanceFromDefaultBranch else { return }
        distanceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let distance = await distanceFromDefaultBranch(branch), !Task.isCancelled, let self else { return }
            let row = outlineView.row(forItem: node)
            guard row >= 0, let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView else { return }
            cell.showDistance(distance)
        }
    }

    func updateHover() {
        updateDistanceToolTip()
        let linked = hoveredWorktreePath
        outlineView.enumerateAvailableRowViews { rowView, row in
            guard let rowView = rowView as? SidebarRowView else { return }
            rowView.isHovered = row == hoveredRow
            rowView.isMenuTarget = row == menuRow
            rowView.isLinkHighlighted = linked != nil && { if case .worktree(let info, _) = node(atRow: row)?.item { info.worktree.path == linked } else { false } }()
        }
    }
}

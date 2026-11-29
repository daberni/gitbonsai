import AppKit
import GitEngine

private typealias M = Theme.Sidebar

extension SidebarView: NSOutlineViewDataSource {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? SidebarNode)?.children.count ?? roots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? SidebarNode)?.children[index] ?? roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? SidebarNode)?.isExpandable ?? false
    }
}

extension SidebarView: NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        let cell = outlineView.makeView(withIdentifier: SidebarCellView.identifier, owner: nil) as? SidebarCellView ?? {
            let cell = SidebarCellView()
            cell.plusButton.target = self
            cell.plusButton.action = #selector(plusClicked)
            return cell
        }()
        cell.show(node, expanded: outlineView.isItemExpanded(node))
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        guard let node = item as? SidebarNode else { return nil }
        let rowView = outlineView.makeView(withIdentifier: SidebarRowView.identifier, owner: nil) as? SidebarRowView ?? SidebarRowView()
        rowView.topGap = 0
        switch node.item {
        case .header:
            rowView.mark = .none
            rowView.takesHover = false
            rowView.topGap = Theme.Space.xs
        case .worktree(_, let isCurrent):
            rowView.mark = isCurrent ? .current : .none
            rowView.takesHover = true
        case .row(let row):
            rowView.mark = row.isCheckedOut ? .current : .none
            rowView.takesHover = row.target != nil || row.slot == .chevronRight
        }
        return rowView
    }

    func outlineView(_ outlineView: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int) {
        guard let rowView = rowView as? SidebarRowView else { return }
        rowView.isHovered = row == hoveredRow
        rowView.isMenuTarget = row == menuRow
        if let linked = hoveredWorktreePath, case .worktree(let info, _) = node(atRow: row)?.item { rowView.isLinkHighlighted = info.worktree.path == linked } else { rowView.isLinkHighlighted = false }
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        switch (item as? SidebarNode)?.item {
        case .header: M.headerHeight + Theme.Space.xs
        case .worktree: M.worktreeHeight
        default: M.rowHeight
        }
    }

    /// Headers take the selection from the keyboard, so arrows can reach and fold them, but not from a click, which only folds them.
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard case .header = (item as? SidebarNode)?.item else { return true }
        return NSApp.currentEvent?.type == .keyDown || isRestoring
    }

    /// Moving through branches and worktrees with the arrow keys or type-select shows each in the history, as a click does.
    /// A click on a row shows it again through `clicked()`, which also covers a click on the row already selected.
    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isRestoring, let node = node(atRow: outlineView.selectedRow) else { return }
        switch node.item {
        case .worktree(let info, _):
            if let head = info.worktree.headSHA { onSelectCommit?(head) }
        case .row(let row):
            if let target = row.target.map({ ObjectName($0) }), row.ref != nil || target == GraphViewModel.wipID || target == model?.headSHA, !node.isExpandable { onSelectCommit?(target) }
        case .header:
            break
        }
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        switch (item as? SidebarNode)?.item {
        case .header(_, let title, _, _, _): title
        case .worktree(let info, _): (info.worktree.path as NSString).lastPathComponent
        case .row(let row): row.text
        case nil: nil
        }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        expansionChanged(notification, collapsed: false)
    }

    func outlineViewItemWillCollapse(_ notification: Notification) {
        if collapsingItem == nil { collapsingItem = notification.userInfo?["NSObject"] as? SidebarNode }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        expansionChanged(notification, collapsed: true)
    }
}

extension SidebarView: NSMenuDelegate {
    func menuDidClose(_ menu: NSMenu) {
        menuRow = -1
        updateHover()
    }
}

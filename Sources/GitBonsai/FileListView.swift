import GitBonsaiCore
import AppKit
import GitEngine

/// Sections of file rows with a caption and an optional action, and the selected files across all of them, in one table that creates views only for the visible rows.
/// A click selects one file, or deselects it when it is the only one; ⌘-click toggles a file, ⇧-click selects the range from the last clicked one.
/// The table has no scroll view of its own: it is as tall as its rows and scrolls with the detail panel, which still limits the views to the visible ones.
final class FileListView: NSView {
    private static let fileRowIdentifier = NSUserInterfaceItemIdentifier("fileRow")

    struct Section {
        /// A link on the right of the header; a destructive one reads in the warning colour.
        struct Action {
            let title: String
            var isDestructive = false
            var perform: () -> Void = {}
            /// Opens below the link instead of running `perform`, as "Resolve all" does.
            var menu: (() -> NSMenu)? = nil
        }
        let title: String
        let rows: [FileRowView.Model]
        /// Links on the right, for instance "Discard all…" and "Stage all".
        let actions: [Action]
        /// A title that names something, such as a commit's short SHA, keeps its case.
        var isName = false
        var toolTip: String?

        init(title: String, rows: [FileRowView.Model], actions: [Action] = [], isName: Bool = false, toolTip: String? = nil) {
            self.title = title
            self.rows = rows
            self.actions = actions
            self.isName = isName
            self.toolTip = toolTip
        }
    }

    /// A table row: a section's header or one of its files.
    fileprivate enum Row {
        case header(Int)
        case file(Int)
    }

    /// The selection changed by a click or a key; empty when the last file was deselected.
    var onSelect: (([FileSelection]) -> Void)?
    var onAction: (([FileSelection], FileRowView.Action) -> Void)?
    /// Space while the list has the focus.
    var onToggle: (() -> Void)?
    /// The context menu's entries for the files it acts on; none leaves the row without a menu.
    var menuItems: (([FileRowView.Model]) -> [NSMenuItem])?
    /// In row order.
    var selection: [FileSelection] = [] { didSet { applySelection() } }
    /// Where ⇧-click and ⇧-arrow ranges start, and where the arrow keys move from.
    private var anchor: FileSelection?
    private var cursor: FileSelection?
    /// While the rows belong to an earlier selection they take no clicks or keys; once loading takes long they are hidden and keep their room.
    enum Freshness { case current, stale, loading }
    var freshness = Freshness.current {
        didSet { table.isHidden = freshness == .loading }
    }
    /// The rows shown, in order.
    private(set) var models: [FileRowView.Model] = []
    private var sections: [Section] = []
    private var rows: [Row] = []
    /// The table row of every file, by its position in `models`.
    private var tableRows: [Int] = []
    private var rowOfFile: [FileSelection: Int] = [:]
    private let table = FileTable()
    private lazy var hover = ListHover(view: table, cursorUpdate: true)
    private lazy var heightConstraint = heightAnchor.constraint(equalToConstant: 0)

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightConstraint.isActive = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        column.resizingMask = []
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.focusRingType = .none
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsTypeSelect = true
        table.gridStyleMask = []
        table.list = self
        table.dataSource = self
        table.delegate = self
        addSubview(table)
        hover.onChange = { [weak self] _ in self?.applyHover() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hover.attach()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        table.tableColumns.first?.width = bounds.width
        table.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        freshness == .current ? super.hitTest(point) : nil
    }

    /// `keepingPlace`: when the selected files leave the list, as after staging, the files still there stay selected, else the file that took their place in the rows shown before; the change reaches `onSelect` once.
    func show(_ sections: [Section], keepingPlace: Bool = false) {
        let following = keepingPlace ? fileFollowingSelection() : nil
        // From handing over the rows until the table draws the first of them.
        table.loading?.end("replaced")
        table.loading = Signposts.begin("files.load", "\(sections.reduce(0) { $0 + $1.rows.count }) files")
        freshness = .current
        self.sections = sections
        rows = []
        models = []
        tableRows = []
        for (index, section) in sections.enumerated() {
            rows.append(.header(index))
            for model in section.rows {
                tableRows.append(rows.count)
                rows.append(.file(models.count))
                models.append(model)
            }
        }
        rowOfFile = Dictionary(models.enumerated().map { ($1.selection, $0) }, uniquingKeysWith: { first, _ in first })
        let headerHeights = sections.indices.reduce(0) { $0 + headerHeight($1) }
        heightConstraint.constant = headerHeights + CGFloat(models.count) * Theme.FileList.rowHeight
        table.reloadData()
        let kept = selection.filter { rowOfFile[$0] != nil }
        guard keepingPlace, kept != selection else { return applySelection() }
        if kept.isEmpty, let following, rowOfFile[following] != nil {
            choose(following)
        } else {
            if let anchor, !kept.contains(anchor) { self.anchor = nil }
            if let cursor, !kept.contains(cursor) { self.cursor = nil }
            select(kept)
        }
    }

    private func headerHeight(_ section: Int) -> CGFloat {
        Theme.FileList.sectionHeight + (section > 0 ? Theme.FileList.sectionGap : 0)
    }

    // MARK: Hover

    /// Only the row under the pointer shows its hover; the row itself keeps the arrow, only its bare action icons are link-like.
    private func applyHover() {
        var overAction = false
        table.enumerateAvailableRowViews { rowView, row in
            guard let cell = rowView.view(atColumn: 0) as? FileRowView else { return }
            let state = hover(of: cell, at: row)
            cell.setHover(state)
            if state?.action != nil { overAction = true }
        }
        // Links elsewhere in the table, such as a section's "Stage all", show the pointing hand too; without this the table's own updates would set the arrow over them.
        if let point = hover.point, LinkCursor.isLink(at: point, in: table) { overAction = true }
        if hover.point != nil || !overAction { LinkCursor.set(overLink: overAction) }
    }

    private func hover(of cell: FileRowView, at row: Int) -> FileRowView.Hover? {
        guard let point = hover.point, table.row(at: point) == row else { return nil }
        return FileRowView.Hover(action: cell.action(at: cell.convert(point, from: table)))
    }

    // MARK: Selection

    /// The table's own selection mirrors `selection`; the rows draw it themselves.
    private func applySelection() {
        let indexes = IndexSet(selection.compactMap { rowOfFile[$0].map { tableRows[$0] } })
        if table.selectedRowIndexes != indexes { table.selectRowIndexes(indexes, byExtendingSelection: false) }
        table.enumerateAvailableRowViews { rowView, row in
            (rowView.view(atColumn: 0) as? FileRowView)?.isSelected = indexes.contains(row)
        }
    }

    private func select(_ files: [FileSelection]) {
        selection = files
        onSelect?(files)
    }

    private func index(of file: FileSelection?) -> Int? {
        file.flatMap { rowOfFile[$0] }
    }

    private func range(_ start: Int, _ end: Int) -> [FileSelection] {
        models[min(start, end)...max(start, end)].map(\.selection)
    }

    func file(atTableRow row: Int) -> Int? {
        guard rows.indices.contains(row), case let .file(index) = rows[row] else { return nil }
        return index
    }

    // MARK: Keyboard

    /// ↑ and ↓ walk through the rows of all sections as one list; a click on a row gives the list the focus.
    var takesFocus: Bool { !models.isEmpty && freshness == .current }

    /// An arrow moves a single selection on from the last clicked file; with ⇧ it grows or shrinks the range from the anchor instead.
    func moveSelection(by offset: Int, extending: Bool = false) {
        guard !models.isEmpty, freshness == .current else { return }
        let current = index(of: cursor) ?? models.lastIndex { selection.contains($0.selection) }
        let target = current.map { min(max($0 + offset, 0), models.count - 1) } ?? (offset > 0 ? 0 : models.count - 1)
        guard target != current else { return }
        let file = models[target].selection
        if extending, let start = index(of: anchor) {
            cursor = file
            select(range(start, target))
        } else {
            anchor = file
            cursor = file
            select([file])
        }
        table.scrollRowToVisible(tableRows[target])
    }

    /// Type-select chose a file, or it took the place of files that left the list.
    func choose(_ index: Int) {
        let file = models[index].selection
        anchor = file
        cursor = file
        select([file])
        table.scrollRowToVisible(tableRows[index])
    }

    func choose(_ file: FileSelection) {
        index(of: file).map(choose)
    }

    /// The file that takes the selection's place once the selected files leave their section, as in Finder: the first other file after the first selected one in its section, else the last one before it, else none.
    func fileFollowingSelection() -> FileSelection? {
        guard let first = models.firstIndex(where: { selection.contains($0.selection) }) else { return nil }
        var start = 0
        for section in sections {
            let end = start + section.rows.count
            if first < end {
                let remaining = models[start..<end].filter { !selection.contains($0.selection) }
                let after = remaining.first { index(of: $0.selection)! > first }
                return (after ?? remaining.last)?.selection
            }
            start = end
        }
        return nil
    }

    // MARK: Mouse

    func click(_ position: Int, flags: NSEvent.ModifierFlags) {
        let file = models[position].selection
        if flags.contains(.command) {
            anchor = file
            cursor = file
            select(selection.contains(file) ? selection.filter { $0 != file } : models.map(\.selection).filter { selection.contains($0) || $0 == file })
        } else if flags.contains(.shift), let start = index(of: anchor) {
            cursor = file
            select(range(start, position))
        } else if selection == [file] {
            anchor = nil
            cursor = nil
            select([])
        } else {
            anchor = file
            cursor = file
            select([file])
        }
        table.scrollRowToVisible(tableRows[position])
    }

    func perform(_ action: FileRowView.Action, on index: Int) {
        onAction?(targets(of: models[index], fitting: action).map(\.selection), action)
    }

    func menu(for index: Int) -> NSMenu? {
        guard let items = menuItems?(targets(of: models[index])), !items.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        items.forEach(menu.addItem)
        return menu
    }

    /// A row that is part of a larger selection speaks for all selected rows; any other row only for itself, as in Finder.
    private func targets(of model: FileRowView.Model) -> [FileRowView.Model] {
        guard selection.contains(model.selection) else { return [model] }
        return models.filter { selection.contains($0.selection) }
    }

    /// A hovered button acts on every selected file only when each of them offers it.
    private func targets(of model: FileRowView.Model, fitting action: FileRowView.Action) -> [FileRowView.Model] {
        let all = targets(of: model)
        return all.allSatisfy { $0.actions.contains(action) } ? all : [model]
    }

    /// The tag holds the section and the link within it.
    @objc fileprivate func runAction(_ sender: NSButton) {
        let section = sender.tag / FileSectionHeaderView.linksPerSection, link = sender.tag % FileSectionHeaderView.linksPerSection
        guard sections.indices.contains(section), sections[section].actions.indices.contains(link) else { return }
        let action = sections[section].actions[link]
        if let menu = action.menu {
            menu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + Theme.Space.xs), in: sender)
        } else {
            action.perform()
        }
    }
}

extension FileListView: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case let .header(section): headerHeight(section)
        case .file: Theme.FileList.rowHeight
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case let .header(section):
            let header = tableView.makeView(withIdentifier: FileSectionHeaderView.identifier, owner: nil) as? FileSectionHeaderView ?? FileSectionHeaderView()
            header.show(sections[section], tag: section, target: self, action: #selector(runAction(_:)))
            return header
        case let .file(index):
            let model = models[index]
            let cell: FileRowView
            if let reused = tableView.makeView(withIdentifier: Self.fileRowIdentifier, owner: nil) as? FileRowView {
                cell = reused
                cell.model = model
            } else {
                cell = FileRowView(model: model)
                cell.identifier = Self.fileRowIdentifier
            }
            cell.isSelected = selection.contains(model.selection)
            cell.setHover(hover(of: cell, at: row))
            return cell
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { file(atTableRow: row) != nil }

    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        proposed.filteredIndexSet { file(atTableRow: $0) != nil }
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        file(atTableRow: row).map { models[$0].selection.name }
    }

    /// Type-select changes the table's selection directly; it becomes the list's selection like a click.
    func tableViewSelectionDidChange(_ notification: Notification) {
        let chosen = table.selectedRowIndexes.compactMap(file(atTableRow:))
        guard chosen.map({ models[$0].selection }) != selection else { return }
        if chosen.count == 1 { choose(chosen[0]) } else { applySelection() }
    }
}

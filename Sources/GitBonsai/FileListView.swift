import GitBonsaiCore
import AppKit
import GitEngine

/// Sections of file rows with a caption and an optional action, and the selected files across all of them, in one outline view that creates views only for the visible rows.
/// In tree layout each section groups its files in folders the outline view collapses and indents; a folder row stands for all files in it, for selection, its buttons, Space and the context menu.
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
        var actions: [Action] = []
        /// A title that names something, such as a commit's short SHA, keeps its case.
        var isName = false
        var toolTip: String?
        /// Identifies the section across redraws whose title changes, such as one with a count; nil uses the title.
        var key: String?
    }

    /// An outline item: a section's header, a folder of the tree, or one of the files. Headers and each section's top level are siblings at the root.
    final class Node {
        enum Kind {
            case header(Int)
            case folder(section: Int, folder: Int)
            /// The file's position in `models`.
            case file(Int)
        }

        fileprivate let kind: Kind
        fileprivate var children: [Node] = []

        init(_ kind: Kind) {
            self.kind = kind
        }
    }

    /// What a row stands for when it is clicked, selected or reached with the arrows: a file, or a folder with every file in it.
    enum Item: Hashable {
        case file(FileSelection)
        /// The section's key and the folder's path.
        case folder(String, String)
    }

    /// The selection changed by a click or a key; empty when the last file was deselected.
    var onSelect: (([FileSelection]) -> Void)?
    var onAction: (([FileSelection], FileRowView.Action) -> Void)?
    /// Space while the list has the focus.
    var onToggle: (() -> Void)?
    /// The context menu's entries for the files it acts on; none leaves the row without a menu.
    var menuItems: (([FileRowView.Model]) -> [NSMenuItem])?
    /// In row order. A selected folder is the selection of all its files.
    var selection: [FileSelection] = [] { didSet { applySelection() } }
    /// Paths, or folders that fold away; switching keeps the selection and which folders are collapsed.
    var fileLayout = AppSettings.FileListLayout.flat {
        didSet {
            guard fileLayout != oldValue else { return }
            build()
            reload()
        }
    }
    /// Where ⇧-click and ⇧-arrow ranges start, and where the arrow keys move from.
    private var anchor: Item?
    private var cursor: Item?
    /// While the rows belong to an earlier selection they take no clicks or keys; once loading takes long they are hidden and keep their room.
    enum Freshness { case current, stale, loading }
    var freshness = Freshness.current {
        didSet { table.isHidden = freshness == .loading }
    }
    /// Every file, in the order the rows show them; files in a collapsed folder too.
    private(set) var models: [FileRowView.Model] = []
    private(set) var sections: [Section] = []
    /// Where each section's files start in `models`.
    private var sectionStarts: [Int] = []
    /// Each section's folders in tree layout, nil in the flat one.
    private var trees: [FileTree?] = []
    private var roots: [Node] = []
    /// Every item's node, indexed on first use: a list that is only looked at never pays for it.
    private var nodes: [Item: Node] {
        if let indexed = nodeIndex { return indexed }
        var index: [Item: Node] = [:]
        func add(_ node: Node) {
            if let item = item(of: node) { index[item] = node }
            node.children.forEach(add)
        }
        roots.forEach(add)
        nodeIndex = index
        return index
    }
    private var nodeIndex: [Item: Node]?
    /// The collapsed folders' paths by section key, kept while the list shows other files.
    private var collapsed: [String: Set<String>] = [:]
    /// The rows that stand for something, in order; read again on first use after folders opened or closed, so showing a long list does not walk all its rows.
    private var items: [Item] {
        if let visible = visibleItems { return visible }
        let visible = (0..<table.numberOfRows).compactMap(item(atTableRow:))
        visibleItems = visible
        return visible
    }
    private var itemIndex: [Item: Int] {
        if let index = visibleItemIndex { return index }
        let index = Dictionary(items.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        visibleItemIndex = index
        return index
    }
    private var visibleItems: [Item]?
    private var visibleItemIndex: [Item: Int]?
    private var rowOfFile: [FileSelection: Int] = [:]
    private var selectedSet: Set<FileSelection> = []
    /// The folder row that stands for the selection; nil while files are selected one by one. A folder and files are never selected together.
    private var selectedFolder: Item?
    private var folderActions: [Item: [FileRowView.Action]] = [:]
    /// Set while the list itself opens and closes folders, so the outline's notifications leave `collapsed` alone.
    private var isRestoringExpansion = false
    private let table = FileTable()
    private lazy var hover = ListHover(view: table, cursorUpdate: true)

    init() {
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        table.addTableColumn(column)
        table.usePlainRows()
        table.selectionHighlightStyle = .none
        table.focusRingType = .none
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsTypeSelect = true
        table.gridStyleMask = []
        table.indentationPerLevel = Theme.FileList.indent
        table.indentationMarkerFollowsCell = true
        table.autoresizesOutlineColumn = false
        table.outlineTableColumn = column
        table.list = self
        table.dataSource = self
        table.delegate = self
        hover.onChange = { [weak self] _ in self?.applyHover() }

        translatesAutoresizingMaskIntoConstraints = false
        table.translatesAutoresizingMaskIntoConstraints = false
        addSubview(table)
        // The table's intrinsic height is that of its rows, and its column follows its width.
        table.pinEdges(to: self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hover.attach()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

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
        build()
        reload(applying: false)
        let kept = selection.filter { rowOfFile[$0] != nil }
        guard keepingPlace, kept != selection else { return applySelection() }
        if kept.isEmpty, let following, rowOfFile[following] != nil {
            reveal(following)
            choose(.file(following))
        } else {
            if let anchor, !files(of: anchor).allSatisfy(kept.contains) { self.anchor = nil }
            if let cursor, !files(of: cursor).allSatisfy(kept.contains) { self.cursor = nil }
            select(kept)
        }
    }

    /// The files in display order and the outline's items: in tree layout each section's folders, in the flat one only files.
    private func build() {
        models = []
        sectionStarts = []
        trees = []
        roots = []
        nodeIndex = nil
        folderActions = [:]
        for (index, section) in sections.enumerated() {
            let start = models.count
            sectionStarts.append(start)
            roots.append(Node(.header(index)))
            guard fileLayout == .tree else {
                trees.append(nil)
                models += section.rows
                for position in start..<models.count { roots.append(Node(.file(position))) }
                continue
            }
            let tree = FileTree(paths: section.rows.map(\.selection.path))
            trees.append(tree)
            models += tree.order.map { section.rows[$0] }
            // Each node's parent is the innermost open folder of lower depth; the stack holds the folders around the current node.
            var stack: [(node: Node, depth: Int)] = []
            for entry in tree.nodes {
                let depth = tree.depth(of: entry)
                while let last = stack.last, last.depth >= depth { stack.removeLast() }
                let child: Node
                switch entry {
                case .folder(let folder):
                    child = Node(.folder(section: index, folder: folder))
                case .file(let position, _):
                    child = Node(.file(start + position))
                }
                if let parent = stack.last { parent.node.children.append(child) } else { roots.append(child) }
                if case .folder = entry { stack.append((child, depth)) }
            }
        }
        rowOfFile = Dictionary(models.enumerated().map { ($1.selection, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The outline reloads with every folder open that was not collapsed; the selection is drawn again unless the caller still changes it.
    private func reload(applying: Bool = true) {
        table.reloadData()
        if fileLayout == .tree {
            isRestoringExpansion = true
            table.expandItem(nil, expandChildren: true)
            for (index, _) in sections.enumerated() {
                for path in collapsed[key(of: index)] ?? [] {
                    if let node = nodes[.folder(key(of: index), path)] { table.collapseItem(node) }
                }
            }
            isRestoringExpansion = false
        }
        rowsChanged()
        if applying { applySelection() }
    }

    /// Folders opened or closed: the navigable rows and the list's height follow.
    private func rowsChanged() {
        visibleItems = nil
        visibleItemIndex = nil
        // After a click on a disclosure triangle, which animates, the outline does not tell the layout its new height.
        table.invalidateIntrinsicContentSize()
    }

    private func headerHeight(_ section: Int) -> CGFloat {
        Theme.FileList.sectionHeight + (section > 0 ? Theme.FileList.sectionGap : 0)
    }

    /// Collapsed folders belong to the section by its key, so a recount in the title keeps them.
    private func key(of section: Int) -> String {
        sections[section].key ?? sections[section].title
    }

    // MARK: Items

    /// Derived from the node when needed, so building the outline copies no file selections.
    private func item(of node: Node) -> Item? {
        switch node.kind {
        case .header: nil
        case let .folder(section, folder): .folder(key(of: section), trees[section]!.folders[folder].path)
        case let .file(index): .file(models[index].selection)
        }
    }

    private func models(of item: Item) -> [FileRowView.Model] {
        switch item {
        case .file(let file):
            return rowOfFile[file].map { [models[$0]] } ?? []
        case .folder:
            guard case let .folder(section, index)? = nodes[item]?.kind, let tree = trees[section] else { return [] }
            let start = sectionStarts[section], files = tree.folders[index].files
            return Array(models[(start + files.lowerBound)..<(start + files.upperBound)])
        }
    }

    private func files(of item: Item) -> [FileSelection] {
        models(of: item).map(\.selection)
    }

    private func isSelected(_ item: Item) -> Bool {
        if case .file(let file) = item { return selectedFolder == nil && selectedSet.contains(file) }
        return item == selectedFolder
    }

    private func item(atTableRow row: Int) -> Item? {
        (table.item(atRow: row) as? Node).flatMap(item(of:))
    }

    private func tableRow(of item: Item) -> Int? {
        guard let node = nodes[item] else { return nil }
        let row = table.row(forItem: node)
        return row >= 0 ? row : nil
    }

    private func scrollToVisible(_ item: Item) {
        if let row = tableRow(of: item) { table.scrollRowToVisible(row) }
    }

    func isHeader(atTableRow row: Int) -> Bool {
        guard let node = table.item(atRow: row) as? Node, case .header = node.kind else { return false }
        return true
    }

    // MARK: Hover

    /// Only the row under the pointer shows its hover; the row itself keeps the arrow, only its bare action icons are link-like.
    private func applyHover() {
        var overAction = false
        table.enumerateAvailableRowViews { rowView, row in
            guard let cell = rowView.view(atColumn: 0) as? FileListRow else { return }
            let state = hover(of: cell, at: row)
            cell.hover = state
            if state?.action != nil { overAction = true }
        }
        // Links elsewhere in the table, such as a section's "Stage all", show the pointing hand too; without this the table's own updates would set the arrow over them.
        if let point = hover.point, LinkCursor.isLink(at: point, in: table) { overAction = true }
        if hover.point != nil || !overAction { LinkCursor.set(overLink: overAction) }
    }

    private func hover(of cell: FileListRow, at row: Int) -> FileRowView.Hover? {
        guard let point = hover.point, table.row(at: point) == row else { return nil }
        return FileRowView.Hover(action: cell.action(at: cell.convert(point, from: table)))
    }

    // MARK: Selection

    /// The table's own selection mirrors `selection`; the rows draw it themselves. Either the chosen folder shows as selected or the selected files, never both.
    private func applySelection() {
        selectedSet = Set(selection)
        if let folder = selectedFolder, files(of: folder) != selection { selectedFolder = nil }
        var indexes = IndexSet()
        if !selectedSet.isEmpty {
            for item in items where isSelected(item) {
                if let row = tableRow(of: item) { indexes.insert(row) }
            }
        }
        if table.selectedRowIndexes != indexes { table.selectRowIndexes(indexes, byExtendingSelection: false) }
        table.enumerateAvailableRowViews { rowView, row in
            (rowView.view(atColumn: 0) as? FileListRow)?.isSelected = indexes.contains(row)
        }
    }

    private func select(_ files: [FileSelection], folder: Item? = nil) {
        selectedFolder = folder
        selection = files
        onSelect?(files)
    }

    /// The file rows from `start` to `end`; a range never takes in folders.
    private func range(_ start: Int, _ end: Int) -> [FileSelection] {
        items[min(start, end)...max(start, end)].compactMap { if case .file(let file) = $0 { file } else { nil } }
    }

    private func folder(_ item: Item) -> Item? {
        if case .folder = item { item } else { nil }
    }

    func isItem(atTableRow row: Int) -> Bool { item(atTableRow: row) != nil }

    // MARK: Keyboard

    /// ↑ and ↓ walk through the rows of all sections as one list; a click on a row gives the list the focus.
    var takesFocus: Bool { !models.isEmpty && freshness == .current }

    /// An arrow moves a single selection on from the last clicked row; with ⇧ it grows or shrinks the range from the anchor instead.
    func moveSelection(by offset: Int, extending: Bool = false) {
        guard !items.isEmpty, freshness == .current else { return }
        let current = cursor.flatMap { itemIndex[$0] } ?? items.lastIndex(where: isSelected)
        let target = current.map { min(max($0 + offset, 0), items.count - 1) } ?? (offset > 0 ? 0 : items.count - 1)
        guard target != current else { return }
        move(to: target, extending: extending)
    }

    /// Goes on from the last selected row, or back from the first one.
    func moveBeyondSelection(by offset: Int) {
        guard freshness == .current, let edge = offset > 0 ? items.lastIndex(where: isSelected) : items.firstIndex(where: isSelected), items.indices.contains(edge + offset) else { return }
        move(to: edge + offset)
    }

    private func move(to target: Int, extending: Bool = false) {
        let item = items[target]
        if extending, let start = anchor.flatMap({ itemIndex[$0] }) {
            cursor = item
            select(range(start, target))
        } else {
            selectOnly(item)
        }
        scrollToVisible(item)
    }

    /// → opens the folder at the cursor, or steps into it when it is open; ← closes it, or steps out to the folder around the row, as in Finder. Only in tree layout.
    /// - Returns: Whether the key meant something here.
    func expandOrCollapse(_ expand: Bool) -> Bool {
        guard fileLayout == .tree, freshness == .current, let cursor, let node = nodes[cursor], let index = itemIndex[cursor] else { return false }
        if case .folder = node.kind {
            if expand != table.isItemExpanded(node) {
                if expand { table.expandItem(node) } else { table.collapseItem(node) }
                return true
            }
            if expand {
                if items.indices.contains(index + 1), table.parent(forItem: nodes[items[index + 1]]) as? Node === node { move(to: index + 1) }
                return true
            }
        } else if expand {
            return false
        }
        guard let parent = (table.parent(forItem: node) as? Node).flatMap(item(of:)), let parentIndex = itemIndex[parent] else { return false }
        move(to: parentIndex)
        return true
    }

    /// Type-select chose a row, or a file took the place of files that left the list.
    private func choose(_ item: Item) {
        selectOnly(item)
        scrollToVisible(item)
    }

    private func selectOnly(_ item: Item) {
        anchor = item
        cursor = item
        select(files(of: item), folder: folder(item))
    }

    /// The section of the file at `position` in `models`.
    private func section(of position: Int) -> Int? {
        sectionStarts.lastIndex { $0 <= position }
    }

    /// Opens the collapsed folders around `file`, so the file chosen in place of the ones that left shows its row.
    private func reveal(_ file: FileSelection) {
        guard fileLayout == .tree, tableRow(of: .file(file)) == nil, let position = rowOfFile[file] else { return }
        guard let section = section(of: position) else { return }
        let key = key(of: section)
        for path in (collapsed[key] ?? []).filter({ file.path.hasPrefix($0) }).sorted(by: { $0.count < $1.count }) {
            if let node = nodes[.folder(key, path)] { table.expandItem(node) }
        }
    }

    /// The file that takes the selection's place once the selected files leave their section, as in Finder: the first other file after the first selected one in its section, else the last one before it, else none.
    private func fileFollowingSelection() -> FileSelection? {
        guard let first = models.firstIndex(where: { selectedSet.contains($0.selection) }), let section = section(of: first) else { return nil }
        let start = sectionStarts[section]
        let remaining = models[start..<start + sections[section].rows.count].filter { !selectedSet.contains($0.selection) }
        let after = remaining.first { rowOfFile[$0.selection]! > first }
        return (after ?? remaining.last)?.selection
    }

    // MARK: Mouse

    func click(atTableRow row: Int, flags: NSEvent.ModifierFlags) {
        guard let item = item(atTableRow: row), let position = itemIndex[item] else { return }
        let files = files(of: item)
        if flags.contains(.command), case .file(let file) = item {
            anchor = item
            cursor = item
            if isSelected(item) {
                select(selection.filter { $0 != file })
            } else {
                let chosen = (selectedFolder == nil ? selectedSet : []).union([file])
                select(models.map(\.selection).filter(chosen.contains))
            }
        } else if flags.contains(.shift), case .file = item, let start = anchor.flatMap({ itemIndex[$0] }) {
            cursor = item
            select(range(start, position))
        } else if isSelected(item), selection == files {
            anchor = nil
            cursor = nil
            select([])
        } else {
            selectOnly(item)
        }
        table.scrollRowToVisible(row)
    }

    func perform(_ action: FileRowView.Action, atTableRow row: Int) {
        guard let item = item(atTableRow: row) else { return }
        Log.command.info("\(String(describing: action), privacy: .public) from file row")
        onAction?(targets(of: item, fitting: action).map(\.selection), action)
    }

    func menu(atTableRow row: Int) -> NSMenu? {
        guard let item = item(atTableRow: row), let items = menuItems?(targets(of: item)), !items.isEmpty else { return nil }
        return MenuAdapter.menu(items: items)
    }

    /// A row that is part of a larger selection speaks for all selected rows; any other row only for itself, as in Finder.
    private func targets(of item: Item) -> [FileRowView.Model] {
        guard isSelected(item) else { return models(of: item) }
        return models.filter { selectedSet.contains($0.selection) }
    }

    /// A hovered button acts on every selected file only when each of them offers it.
    private func targets(of item: Item, fitting action: FileRowView.Action) -> [FileRowView.Model] {
        let all = targets(of: item)
        return all.allSatisfy { $0.actions.contains(action) } ? all : models(of: item)
    }

    /// The buttons a folder offers: those every file in it offers.
    private func actions(of item: Item) -> [FileRowView.Action] {
        if let cached = folderActions[item] { return cached }
        let files = models(of: item)
        let actions = files.first?.actions.filter { action in files.allSatisfy { $0.actions.contains(action) } } ?? []
        folderActions[item] = actions
        return actions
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

extension FileListView: NSOutlineViewDataSource, NSOutlineViewDelegate {
    private static let folderRowIdentifier = NSUserInterfaceItemIdentifier("folderRow")

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Node)?.children.count ?? roots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? Node)?.children[index] ?? roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? Node, case .folder = node.kind else { return false }
        return true
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let node = item as? Node, case .header(let section) = node.kind else { return Theme.FileList.rowHeight }
        return headerHeight(section)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node else { return nil }
        let row = outlineView.row(forItem: node)
        switch node.kind {
        case let .header(section):
            let header = outlineView.makeView(withIdentifier: FileSectionHeaderView.identifier, owner: nil) as? FileSectionHeaderView ?? FileSectionHeaderView()
            header.show(sections[section], tag: section, target: self, action: #selector(runAction(_:)))
            return header
        case let .folder(section, index):
            let folder = trees[section]!.folders[index]
            let item = self.item(of: node)!
            let model = FolderRowView.Model(name: folder.name, count: folder.files.count, actions: actions(of: item))
            let cell: FolderRowView
            if let reused = outlineView.makeView(withIdentifier: Self.folderRowIdentifier, owner: nil) as? FolderRowView {
                cell = reused
                cell.model = model
            } else {
                cell = FolderRowView(model: model)
                cell.identifier = Self.folderRowIdentifier
            }
            cell.isSelected = isSelected(item)
            cell.hover = hover(of: cell, at: row)
            return cell
        case let .file(index):
            let model = models[index]
            let cell: FileRowView
            if let reused = outlineView.makeView(withIdentifier: Self.fileRowIdentifier, owner: nil) as? FileRowView {
                cell = reused
                cell.model = model
            } else {
                cell = FileRowView(model: model)
                cell.identifier = Self.fileRowIdentifier
            }
            cell.showsDirectory = fileLayout == .flat
            cell.isSelected = isSelected(.file(model.selection))
            cell.hover = hover(of: cell, at: row)
            return cell
        }
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { (item as? Node).flatMap(self.item(of:)) != nil }

    func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        proposed.filteredIndexSet { isItem(atTableRow: $0) }
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        guard let node = item as? Node else { return nil }
        switch node.kind {
        case .header: return nil
        case let .folder(section, index): return trees[section]!.folders[index].name
        case let .file(index): return models[index].selection.name
        }
    }

    /// Type-select changes the table's selection directly; it becomes the list's selection like a click.
    func outlineViewSelectionDidChange(_ notification: Notification) {
        let chosen = table.selectedRowIndexes.compactMap(item(atTableRow:))
        guard chosen.flatMap(files(of:)) != selection else { return }
        if chosen.count == 1 { choose(chosen[0]) } else { applySelection() }
    }

    /// A disclosure triangle, ⌥-click on one, ← or → opened or closed folders; the list remembers them for the next redraw.
    func outlineViewItemDidExpand(_ notification: Notification) { folderToggled(notification, isCollapsed: false) }
    func outlineViewItemDidCollapse(_ notification: Notification) { folderToggled(notification, isCollapsed: true) }

    private func folderToggled(_ notification: Notification, isCollapsed: Bool) {
        guard !isRestoringExpansion else { return }
        if case let .folder(key, path)? = (notification.userInfo?["NSObject"] as? Node).flatMap(item(of:)) {
            if isCollapsed { collapsed[key, default: []].insert(path) } else { collapsed[key]?.remove(path) }
        }
        rowsChanged()
        applySelection()
    }
}

/// A row of the file list that shows selection and hover and has action buttons: a file or a folder.
@MainActor
protocol FileListRow: NSView {
    var isSelected: Bool { get set }
    /// The file list tracks the pointer for all rows and tells the one under it; nil while the pointer is elsewhere.
    var hover: FileRowView.Hover? { get set }
    var actions: [FileRowView.Action] { get }
}

extension FileListRow {
    /// The right-hand slot always reserves room for the buttons, so the name keeps its place and cut whether or not the row is hovered.
    var actionsWidth: CGFloat {
        guard !actions.isEmpty else { return 0 }
        return bounds.maxX - Theme.Space.xs - FileRowView.actionRect(actions.count - 1, in: bounds).minX
    }

    func action(at point: CGPoint) -> FileRowView.Action? {
        actions.indices.first { FileRowView.actionRect($0, in: bounds).contains(point) }.map { actions[$0] }
    }

    /// The wash of a selected or hovered row.
    func drawGround() {
        guard isSelected || hover != nil else { return }
        (isSelected ? Theme.surfaceSelected : Theme.Window.panelRowHover).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.FileList.rowRadius, yRadius: Theme.FileList.rowRadius).fill()
    }
}

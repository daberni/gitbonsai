import GitBonsaiCore
import AppKit
import GitEngine
import GraphLayout

/// The history column of a repository tab: the column header, the virtualised table of rows, selection and navigation.
@MainActor
final class HistoryViewController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    let view = NSView()
    let tableView = HistoryTableView()
    let columnsController: HistoryColumnsController
    private let observers = NotificationObservers()
    /// The row selected last; with several selected, the others are in `selectedRows`.
    var selectedRow = -1
    /// Several rows when commits are compared (⌘-click, ⇧-click); never the working directory among them.
    var selectedRows = IndexSet()
    /// The selected row and its kind while exactly one is selected; nil while the rows are rebuilt and the selection points past them.
    var singleSelection: (row: Int, kind: HistoryRows.Kind)? {
        guard selectedRows.count == 1, let row = selectedRows.first, viewModel.state.history.kinds.indices.contains(row) else { return nil }
        return (row, viewModel.state.history.kinds[row])
    }

    /// The one commit selected, when it is a commit and not the working directory or a stash.
    var selectedCommitForMessage: Commit? {
        guard let selection = singleSelection, selection.kind == .commit || selection.kind == .merge else { return nil }
        return viewModel.state.history.commits[selection.row]
    }

    /// The commit of the selected row. Rows are rebuilt before the table hears of it, so the index alone no longer names the commit then.
    var selectedID: ObjectName?
    /// The commits of the other selected rows, kept by ID for the same reason.
    var otherSelectedIDs: [ObjectName] = []
    /// The commit whose node the graph last scrolled to; a reload that selects it again keeps the user's sideways scroll.
    private var revealedID: ObjectName?
    /// While the table takes in new rows, its passing selections are no choice of the user's.
    var isApplyingRows = false
    private var multiSelection = HistoryMultiSelection()
    private let toolTips = HistoryRowToolTips()
    private var isExtendingRange = false
    /// The selected commit, the others selected with it, and how far its row sat below the top of the visible area.
    struct Anchor {
        let id: ObjectName
        let others: [ObjectName]
        let offset: CGFloat
        /// The history was scrolled to its very top: it stays there, so rows added above show and the selection moves down instead.
        let pinnedToTop: Bool
    }

    /// What a reload shows once it finished: the anchor to restore, or nil for the current row.
    var focusAfterReload: Anchor?
    /// Commits a rewrite replaced, by their old ID: the selection follows them to their new rows once the history is read again.
    var rewrittenCommits: [ObjectName: ObjectName] = [:]
    /// A reload asked to select HEAD once it finished.
    /// A reload asked to bring the current row into view once it finished, since the action moved HEAD.
    var currentAfterReload = false
    /// A refresh kept its place after the selected commit left the history; nothing is selected on its behalf until the user picks a row.
    var staysUnselected = false
    let search: CommitSearchViewModel
    private weak var searchField: CommitSearchField?

    /// The selection changed; empty when nothing is selected.
    var onSelect: ((IndexSet) -> Void)?
    /// Double click on a row, while no other rows are selected, with the ref pill it hit, in the row or in its expanded labels. Rows are passed on by their commit ID, so the receiver never meets a row a reload moved.
    var onActivate: ((_ commitID: ObjectName, PillRef?) -> Void)?
    /// Items for the context menu of a row.
    var menuItems: ((_ commitID: ObjectName) -> [NSMenuItem])?
    /// Items for the context menu of one ref pill of a row, in the row and in its expanded labels.
    var pillMenuItems: ((_ commitID: ObjectName, PillRef) -> [NSMenuItem])?

    let viewModel: RepositoryViewModel
    private let header = HistoryHeaderView()
    private let guide = ColumnGuideView()
    private let scroll = NSScrollView()
    private let fade = StatusBarFadeView()
    /// Height of the status bar the rows scroll underneath, 0 without one; the last row can still be scrolled clear of it and its fade.
    var bottomInset: CGFloat = 0 {
        didSet {
            scroll.contentInsets.bottom = coveredHeight
            fade.isHidden = bottomInset == 0
        }
    }
    /// How much of the rows' room the status bar and its fade cover.
    var coveredHeight: CGFloat { bottomInset == 0 ? 0 : bottomInset + Theme.Window.statusBarFade }
    /// Expands a row's ref pills that the label column cuts off.
    let refOverlay: RefOverlayController

    /// Pictures for the authors' nodes.
    private let avatars: AvatarStore

    init(context: TabContext) {
        viewModel = context.model
        avatars = context.app.avatars
        columnsController = HistoryColumnsController(header: header, table: tableView, guide: guide, store: ColumnStore(persistence: context.app.persistence), settings: context.settings)
        search = CommitSearchViewModel(state: viewModel.state)
        refOverlay = RefOverlayController(table: tableView)
        super.init()
        tableView.onCancel = { [weak self] in self?.cancel() ?? false }
        refOverlay.select = { [weak self] row in self?.select(row: row, scroll: false) }
        refOverlay.activate = { [weak self] row, pill in self?.activate(row: row, pill: pill) }
        refOverlay.menuItems = { [weak self] row in self?.menuItems(row: row) ?? [] }
        refOverlay.pillMenuItems = { [weak self] row, ref in self?.commitID(at: row).flatMap { id in self?.pillMenuItems?(id, ref) } ?? [] }
        columnsController.onChange = { [weak self] in self?.reloadAvailableRows() }
        tableView.onModifiedClick = { [weak self] row, flags in self?.extendSelection(to: row, flags: flags) ?? false }
        search.onChange = { [weak self] in
            self?.reloadAvailableRows()
            self?.updateSearchCounter()
        }
        search.selectedRow = { [weak self] in self?.selectedRow ?? -1 }
        observers.observe(AvatarStore.didChange) { [weak self] in self?.reloadAvailableRows() }
        // Selecting through the table leaves the search field first responder, so typing goes on.
        search.onJump = { [weak self] row in self?.select(row: row, scroll: true) }
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = Theme.Graph.rowHeight
        tableView.usePlainRows()
        tableView.backgroundColor = Theme.surface0
        tableView.selectionHighlightStyle = .none
        tableView.allowsMultipleSelection = true
        tableView.gridStyleMask = []
        tableView.target = self
        tableView.doubleAction = #selector(activateClickedRow(_:))
        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu
        let column = NSTableColumn(identifier: .init("history"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.automaticallyAdjustsContentInsets = false
        fade.isHidden = true
        scroll.backgroundColor = Theme.surface0
        // Tooltip rects do not follow a resize; the columns right of the commit text move with the width.
        tableView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(tableResized(_:)), name: NSView.frameDidChangeNotification, object: tableView)

        scroll.documentView = tableView
        view.addConstrainedSubviews([header, scroll, fade, guide])
        guide.pinEdges(to: view)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Theme.Window.columnHeader),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            fade.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            fade.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            fade.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            fade.heightAnchor.constraint(equalToConstant: Theme.Window.statusBar + Theme.Window.statusBarFade),
        ])
    }

    @objc private func tableResized(_ notification: Notification) {
        tableView.enumerateAvailableRowViews { rowView, _ in
            guard let view = rowView.view(atColumn: 0) as? GraphRowView, let model = view.model else { return }
            toolTips.install(on: view, model: model, width: tableView.bounds.width)
        }
    }

    // MARK: Selection and navigation

    func navigate(to sha: ObjectName) {
        guard let index = viewModel.state.history.rowIndex(of: sha) else { NSSound.beep(); return }
        search.userSelected()
        select(row: index, scroll: true)
    }

    /// Selects the uncommitted changes when there are any, otherwise HEAD. The changes sit in the first row, so HEAD is scrolled to separately.
    func selectCurrentRow(scrollToHead: Bool) {
        guard let row = viewModel.currentRow else { return }
        select(row: row, scroll: false)
        guard scrollToHead, let head = viewModel.state.headSHA, let headRow = viewModel.state.history.rowIndex(of: head) else { return }
        scrollWithContext(to: headRow)
        // The working directory row sits at the top, possibly far above HEAD; the selection always ends up on screen.
        if row != headRow { tableView.scrollRowToVisible(row) }
    }

    /// Esc closes expanded labels; otherwise, without an active search, it goes back to where the work is: the working directory row when it has changes, else HEAD.
    private func cancel() -> Bool {
        if refOverlay.cancel() { return true }
        guard search.search == nil, let row = viewModel.currentRow else { return false }
        search.userSelected()
        select(row: row, scroll: true)
        return true
    }

    func select(row: Int, scroll: Bool) {
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        if scroll { scrollWithContext(to: row) }
    }

    func select(rows: IndexSet, scrollTo row: Int) {
        tableView.selectRowIndexes(rows, byExtendingSelection: false)
        scrollWithContext(to: row)
    }

    /// Read from the click's own flags, so posted clicks select the same way as real ones.
    private func extendSelection(to row: Int, flags: NSEvent.ModifierFlags) -> Bool {
        guard let rows = multiSelection.rows(afterClickOn: row, flags: flags, selected: tableView.selectedRowIndexes, lastSelected: selectedRow, wipRow: viewModel.state.history.kinds.firstIndex(of: .wip)) else { return true }
        search.userSelected()
        isExtendingRange = true
        tableView.selectRowIndexes(rows, byExtendingSelection: false)
        isExtendingRange = false
        return true
    }

    /// Leaves a few rows of context above the target.
    private func scrollWithContext(to row: Int) {
        let context = tableView.rect(ofRow: max(row - 3, 0)).union(tableView.rect(ofRow: min(row + 6, viewModel.state.history.rows.count - 1)))
        guard let clipView = tableView.enclosingScrollView?.contentView else { return }
        var visible = clipView.documentVisibleRect
        visible.size.height -= coveredHeight
        guard !visible.contains(context) else { return }
        let y = context.minY < visible.minY ? context.minY : context.maxY - visible.height
        // Scrolling the clip view through AppKit animates during a key event, such as an arrow or space in the sidebar; setting its origin moves at once, as for a click.
        clipView.setBoundsOrigin(clipView.constrainBoundsRect(NSRect(origin: NSPoint(x: visible.minX, y: y), size: clipView.bounds.size)).origin)
        tableView.enclosingScrollView?.reflectScrolledClipView(clipView)
    }

    // MARK: Search

    /// The field drives the search; its counter follows the matches and the selection.
    func connect(searchField field: CommitSearchField) {
        searchField = field
        field.onChange = { [weak self] text in
            self?.search.setQuery(text)
            self?.updateSearchCounter()
        }
        field.onStep = { [weak self] forward in self?.stepSearch(forward: forward) }
    }

    /// Selects the next or previous match; without matches the counter already says so.
    private func stepSearch(forward: Bool) {
        guard let row = search.step(from: selectedRow, forward: forward) else { return }
        search.userSelected()
        select(row: row, scroll: true)
    }

    private func updateSearchCounter() {
        searchField?.counterText = search.counter(selectedRow: selectedRow)?.text
    }

    /// While several rows are selected a double click only adds to the comparison: ⌘-clicking quickly must not check anything out.
    @objc private func activateClickedRow(_ sender: Any?) {
        let index = tableView.clickedRow >= 0 ? tableView.clickedRow : selectedRow
        guard index >= 0, selectedRows.count <= 1 else { return }
        let point = NSApp.currentEvent.map { tableView.convert($0.locationInWindow, from: nil) }
        activate(row: index, pill: point.flatMap(refOverlay.pill(at:)))
    }

    private func activate(row: Int, pill: PillRef?) {
        guard let id = commitID(at: row) else { return }
        onActivate?(id, pill)
    }

    private func menuItems(row: Int) -> [NSMenuItem] {
        commitID(at: row).flatMap { menuItems?($0) } ?? []
    }

    /// The commit, stash or working directory a row shows.
    private func commitID(at row: Int) -> ObjectName? {
        viewModel.state.history.commits.indices.contains(row) ? viewModel.state.history.commits[row].id : nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard tableView.menuRow >= 0 else { return }
        menuItems(row: tableView.menuRow).forEach(menu.addItem)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { viewModel.state.history.rows.count }

    /// Asked for clicks and arrow keys only, not for selections made in code. ⇧ with an arrow key follows the same rule for the working directory as a ⇧-click.
    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        search.userSelected()
        return HistoryMultiSelection.pairing(proposed, wipRow: viewModel.state.history.kinds.firstIndex(of: .wip))
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isApplyingRows else { return }
        adoptTableSelection()
    }

    func adoptTableSelection() {
        let previous = selectedRows
        selectedRow = tableView.selectedRow
        selectedRows = tableView.selectedRowIndexes
        selectedID = viewModel.state.history.commits.indices.contains(selectedRow) ? viewModel.state.history.commits[selectedRow].id : nil
        otherSelectedIDs = selectedRows.filter { $0 != selectedRow && viewModel.state.history.commits.indices.contains($0) }.map { viewModel.state.history.commits[$0].id }
        // A choice made while a reload runs replaces what the reload would have restored.
        if selectedRow >= 0 {
            focusAfterReload = nil
            currentAfterReload = false
            staysUnselected = false
        }
        if selectedID != revealedID, viewModel.state.history.rows.indices.contains(selectedRow) {
            revealedID = selectedID
            columnsController.reveal(lane: viewModel.state.history.rows[selectedRow].lane)
        }
        if !isExtendingRange { multiSelection.anchor = selectedRow >= 0 ? selectedRow : nil }
        let changed = previous.symmetricDifference(selectedRows).filteredIndexSet { $0 < viewModel.state.history.rows.count }
        tableView.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integer: 0))
        updateSearchCounter()
        onSelect?(selectedRows)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        guard index < viewModel.state.history.rows.count else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("row")
        let view = (tableView.makeView(withIdentifier: identifier, owner: nil) as? GraphRowView) ?? GraphRowView()
        view.identifier = identifier
        view.model = HistoryRowModel.make(row: index, in: viewModel, avatars: avatars, isSelected: selectedRows.contains(index), columns: columnsController.columns, search: search)
        if let model = view.model { toolTips.install(on: view, model: model, width: tableView.bounds.width) }
        return view
    }
}

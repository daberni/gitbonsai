import GitBonsaiCore
import AppKit

/// The commits of a file's history, newest first, or why there are none.
final class FileHistoryListView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    var onSelect: ((FileHistoryModel.Entry.ID) -> Void)?
    var onRetry: (() -> Void)?
    var menuItems: ((FileHistoryModel.Entry) -> [NSMenuItem])?

    private var entries: [FileHistoryModel.Entry] = []
    private let tableView: NSTableView = FileHistoryTable()
    var preferredFirstResponder: NSView { tableView }
    private let scroll = NSScrollView()
    /// Takes the place of the commits while there are none, and after a failed read, whose list would be incomplete.
    private let emptyState = EmptyStateView()
    /// The table's selection follows the model right now, so it is no choice of the user.
    private var isUpdating = false

    init() {
        super.init(frame: .zero)
        tableView.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry")))
        tableView.headerView = nil
        tableView.intercellSpacing = .zero
        tableView.backgroundColor = Theme.surface1
        tableView.style = .plain
        tableView.allowsEmptySelection = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.setAccessibilityIdentifier("fileHistory.commits")
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        tableView.menu = menu
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = Theme.surface1
        emptyState.onAction = { [weak self] in self?.onRetry?() }

        for view in [scroll, emptyState] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: topAnchor),
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingAnchor),
                view.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        emptyState.isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    func show(_ entries: [FileHistoryModel.Entry], selected: FileHistoryModel.Entry?, phase: FileHistoryModel.Phase) {
        let row = selected.flatMap { selected in entries.firstIndex { $0.id == selected.id } }
        isUpdating = true
        if entries != self.entries {
            self.entries = entries
            tableView.reloadData()
        }
        let moved = row != (tableView.selectedRow < 0 ? nil : tableView.selectedRow)
        if let row { tableView.selectRowIndexes([row], byExtendingSelection: false) } else { tableView.deselectAll(nil) }
        if moved, let row { tableView.scrollRowToVisible(row) }
        isUpdating = false
        let empty = Self.emptyContent(phase, hasEntries: !entries.isEmpty)
        if let empty { emptyState.show(empty) }
        emptyState.isHidden = empty == nil
        scroll.isHidden = empty != nil
    }

    private static func emptyContent(_ phase: FileHistoryModel.Phase, hasEntries: Bool) -> EmptyStateView.Content? {
        switch phase {
        case .failed(let error):
            let message = DiffViewController.message(of: error)
            let retry = EmptyStateView.Content.Action(title: String(localized: "diff.failed.retry", defaultValue: "Retry", bundle: .module), identifier: "fileHistory.retry")
            return EmptyStateView.Content(title: String(localized: "files.history.failed", defaultValue: "The history could not be read", bundle: .module), detail: [message], detailIsCode: true, toolTip: message, action: retry)
        case .loading: return hasEntries ? nil : EmptyStateView.Content(title: String(localized: "history.status.loading", defaultValue: "Loading…", bundle: .module))
        case .loaded: return hasEntries ? nil : EmptyStateView.Content(title: String(localized: "files.history.empty", defaultValue: "No commits", bundle: .module, comment: "In the history window of a file that no commit on the current branch has"))
        }
    }

    func moveSelection(by offset: Int) {
        let row = tableView.selectedRow + offset
        guard entries.indices.contains(row) else { return NSSound.beep() }
        tableView.selectRowIndexes([row], byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { FileHistoryRowView.height(of: entries[row]) }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PanelSelectionRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let view = tableView.makeView(withIdentifier: FileHistoryRowView.identifier, owner: nil) as? FileHistoryRowView ?? FileHistoryRowView()
        view.entry = entries[row]
        return view
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdating, entries.indices.contains(tableView.selectedRow) else { return }
        onSelect?(entries[tableView.selectedRow].id)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard entries.indices.contains(tableView.clickedRow) else { return }
        menuItems?(entries[tableView.clickedRow]).forEach(menu.addItem)
    }
}

private final class FileHistoryTable: NSTableView {
    /// Like a Finder list, a click into an inactive window already chooses the commit.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

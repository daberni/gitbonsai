import AppKit

/// The favourites of the new tab: a table, so reordering them is AppKit's own drag, with its drag image and the gap that opens where a favourite lands.
/// It only lays out and moves rows; `WelcomeListView` keeps the selection and hover across all columns and draws each row.
@MainActor
final class WelcomeFavoritesTable: NSTableView, NSTableViewDataSource, NSTableViewDelegate {
    private typealias M = Theme.Welcome
    private static let rowType = NSPasteboard.PasteboardType("app.gitbonsai.welcome.favorite")

    /// Room before each row for the drag handle, so favourites line up with the rows of other sections.
    static let handleMargin = Theme.Space.xs + M.handleDot + M.handleSpacing + Theme.Space.xs

    private unowned let list: WelcomeListView
    var count = 0 { didSet { reloadData() } }

    init(list: WelcomeListView) {
        self.list = list
        super.init(frame: .zero)
        addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("favorite")))
        headerView = nil
        // Without a scroll view around it the table would follow its superview's width; the list sets its frame.
        columnAutoresizingStyle = .noColumnAutoresizing
        autoresizingMask = []
        backgroundColor = .clear
        intercellSpacing = .zero
        style = .plain
        rowHeight = M.rowHeight
        selectionHighlightStyle = .none
        // The search field keeps the keyboard; arrow keys reach the list through it.
        refusesFirstResponder = true
        draggingDestinationFeedbackStyle = .gap
        setDraggingSourceOperationMask(.move, forLocal: true)
        registerForDraggedTypes([Self.rowType])
        setAccessibilityIdentifier("welcome.favorites")
        dataSource = self
        delegate = self
        target = self
        action = #selector(clicked(_:))
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func menu(for event: NSEvent) -> NSMenu? {
        list.menu(for: event)
    }

    @objc private func clicked(_ sender: Any?) {
        guard clickedRow >= 0, let event = NSApp.currentEvent else { return }
        list.press(favorite: clickedRow, event: event)
    }

    // MARK: Rows

    func numberOfRows(in tableView: NSTableView) -> Int { count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PlainRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = FavoriteCell(list: list)
        cell.index = row
        return cell
    }

    // MARK: Dragging

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.rowType)
        return item
    }

    /// The drag image is the row as it reads unselected and without hover, on the window's background.
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        list.favoriteDragBegan()
        session.draggingFormation = .none
        session.enumerateDraggingItems(options: [], for: self, classes: [NSPasteboardItem.self], searchOptions: [:]) { [unowned self] item, _, _ in
            guard let string = (item.item as? NSPasteboardItem)?.string(forType: Self.rowType), let row = Int(string) else { return }
            let bounds = rect(ofRow: row)
            let image = NSImage(size: bounds.size, flipped: true) { [unowned self] rect in
                let rowFrame = rect.insetBy(dx: 0, dy: 0).divided(atDistance: Self.handleMargin, from: .minXEdge).remainder
                Theme.surface1.setFill()
                NSBezierPath(roundedRect: rowFrame, xRadius: M.rowRadius, yRadius: M.rowRadius).fill()
                list.drawEntry(row, in: rowFrame, plain: true)
                return true
            }
            item.setDraggingFrame(bounds, contents: image)
        }
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        list.favoriteDragEnded()
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === self else { return [] }
        if dropOperation == .on { setDropRow(row, dropOperation: .above) }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let string = info.draggingPasteboard.string(forType: Self.rowType), let source = Int(string) else { return false }
        // The drop row counts the dragged favourite; the move counts without it.
        let target = row > source ? row - 1 : row
        guard target != source else { return false }
        list.moveFavorite(from: source, to: target)
        return true
    }
}

/// Draws nothing itself; the list draws the selection and hover inside the row.
private final class PlainRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawBackground(in dirtyRect: NSRect) {}
}

/// One favourite, drawn by the list as every other row, with its handle in the margin before it.
private final class FavoriteCell: NSView {
    private unowned let list: WelcomeListView
    var index = 0 { didSet { needsDisplay = true } }

    init(list: WelcomeListView) {
        self.list = list
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    private var rowFrame: CGRect { bounds.divided(atDistance: WelcomeFavoritesTable.handleMargin, from: .minXEdge).remainder }

    override func draw(_ dirtyRect: NSRect) {
        list.drawEntry(index, in: rowFrame, plain: false)
    }

    override func resetCursorRects() {
        addCursorRect(CGRect(x: 0, y: 0, width: WelcomeFavoritesTable.handleMargin, height: bounds.height), cursor: .openHand)
    }
}

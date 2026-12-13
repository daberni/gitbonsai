import GitBonsaiCore
import AppKit

/// Column captions above the history, aligned with the columns the rows draw. The boundaries can be dragged, and a right click picks the columns.
final class HistoryHeaderView: NSView {
    var columns = HistoryColumns() { didSet { if columns != oldValue { needsDisplay = true } } }
    /// Full width of the graph with all its lanes; wider than the column means the graph can be scrolled.
    var graphContentWidth: CGFloat = 0 { didSet { needsDisplay = true } }
    var onDrag: ((HistoryColumns.Column, CGFloat) -> Void)?
    /// Double click on the graph boundary: back to the automatic width.
    var onResetGraph: (() -> Void)?
    var makeMenu: (() -> NSMenu)?

    override var isFlipped: Bool { true }

    private var dividers: [(HistoryColumns.Column, CGFloat)] { columns.layout(in: bounds.width).dividers }
    private let cursor = DividerCursor()

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let onDivider = ColumnDividers.hit(convert(event.locationInWindow, from: nil).x, in: dividers) != nil
        cursor.update(overDivider: onDivider && PointerCover.reaches(self, at: event.locationInWindow))
    }

    override func mouseExited(with event: NSEvent) {
        cursor.update(overDivider: false)
    }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }

    override func mouseDown(with event: NSEvent) {
        guard let divider = ColumnDividers.hit(convert(event.locationInWindow, from: nil).x, in: dividers) else { return }
        if event.clickCount == 2, divider == .graph {
            onResetGraph?()
            return
        }
        ColumnDividers.followDrag(in: self) { onDrag?(divider, $0) }
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.surface0.setFill()
        bounds.fill()
        Theme.hairline.setFill()
        // The line ends at the glass panels; the header's ground runs on underneath them.
        let lineWidth = max(bounds.width - columns.leadingInset - columns.trailingInset, 0)
        NSRect(x: columns.leadingInset, y: bounds.height - Theme.Stroke.hairline, width: lineWidth, height: Theme.Stroke.hairline).fill()
        let layout = columns.layout(in: bounds.width)
        // No drawn column dividers, as in macOS 26 tables; the boundaries stay draggable.
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.label, .foregroundColor: Theme.inkMuted, .kern: Theme.labelKern]
        func caption(_ column: HistoryColumns.Column, in range: ClosedRange<CGFloat>?, rightAligned: Bool = false) {
            guard let range else { return }
            let string = NSAttributedString(string: column.title.uppercased(with: AppLanguage.locale), attributes: attributes)
            let size = string.size()
            let x = rightAligned ? range.upperBound - Theme.Cell.trailing - size.width : range.lowerBound + Theme.Cell.leading
            guard x >= range.lowerBound + Theme.Cell.captionClearance, x + size.width <= range.upperBound - Theme.Cell.captionClearance else { return }
            string.draw(at: CGPoint(x: x, y: bounds.midY - size.height / 2))
        }
        caption(.label, in: layout.label, rightAligned: true)
        caption(.graph, in: layout.graph)
        caption(.commit, in: layout.commit)
        caption(.author, in: layout.author)
        caption(.sha, in: layout.sha)
        caption(.date, in: layout.date, rightAligned: true)

        // A thin bar under the caption shows which part of a wider graph is in view.
        if let graph = layout.graph, graphContentWidth > columns.graph + Theme.Stroke.hairline / 2 {
            let header = Theme.ColumnHeader.self
            let track = NSRect(x: graph.lowerBound + header.scrollTrackInset, y: bounds.height - header.scrollTrackInset, width: columns.graph - 2 * header.scrollTrackInset, height: header.scrollTrack)
            let knobWidth = max(track.width * columns.graph / graphContentWidth, header.minimumKnob)
            let fraction = columns.graphScrollX / (graphContentWidth - columns.graph)
            Theme.inkFaint.setFill()
            NSBezierPath(roundedRect: NSRect(x: track.minX + (track.width - knobWidth) * fraction, y: track.minY, width: knobWidth, height: header.scrollTrack), xRadius: header.scrollTrack / 2, yRadius: header.scrollTrack / 2).fill()
        }
    }
}

/// The history table. A sideways scroll over the graph column moves the graph inside its column, and the column boundaries can be dragged over the rows.
final class HistoryTableView: NSTableView {
    /// Returns true when the scroll was used for the graph.
    var onGraphScroll: ((_ deltaX: CGFloat, _ at: NSPoint) -> Bool)?
    var columns = HistoryColumns() {
        didSet {
            guard columns != oldValue else { return }
            onLayoutChange?()
        }
    }
    var onDrag: ((HistoryColumns.Column, CGFloat) -> Void)?
    var onResetGraph: (() -> Void)?
    /// The pointer moved to a point in the table, or left it (nil).
    var onHover: ((NSPoint?) -> Void)?
    /// A press in the label column; returns true when it was taken, such as a click on a "+n" counter.
    var onPressLabels: ((NSPoint) -> Bool)?
    /// A right-click in the label column: a pill's own menu, `.none` when the click was taken without a menu, nil for the row's menu.
    var labelMenu: ((NSPoint) -> LabelMenu?)?
    /// A click on a row with ⌘ or ⇧; returns true when it changed the selection.
    var onModifiedClick: ((_ row: Int, _ flags: NSEvent.ModifierFlags) -> Bool)?
    /// Columns, width or the whole content changed, so anything placed over the rows is stale.
    var onLayoutChange: (() -> Void)?
    /// These rows were drawn again from new models.
    var onRowsReloaded: ((IndexSet) -> Void)?
    /// Escape; returns true when something closed.
    var onCancel: (() -> Bool)?
    /// ⌘↓ goes to the selected commit's parent, ⌘↑ to its child; the table's own ⌘-arrows only scroll, which Home and End also do.
    var onRelative: ((_ parent: Bool) -> Void)?
    private var hoverArea: NSTrackingArea?
    private let cursor = DividerCursor()

    private var dividers: [(HistoryColumns.Column, CGFloat)] { columns.layout(in: bounds.width).dividers }

    /// Over the graph column the sideways part of a gesture scrolls the graph and the vertical part the table, so a diagonal gesture moves both.
    override func scrollWheel(with event: NSEvent) {
        let dx = event.scrollingDeltaX
        guard dx != 0, onGraphScroll?(dx, convert(event.locationInWindow, from: nil)) == true else { return super.scrollWheel(with: event) }
        if event.scrollingDeltaY != 0, let vertical = event.scrollingAxis(.vertical) { super.scrollWheel(with: vertical) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        // Loading more rows only makes the table taller; that leaves the rows on screen where they were.
        if widthChanged { onLayoutChange?() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    /// The expanded pills belong to the hover, so only what lies over the table from outside, such as the command bar, ends it; the boundaries' cursor also gives way to the pills.
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        let reached = PointerCover.reaches(self, at: event.locationInWindow, throughOverlays: true)
        onHover?(reached ? point : nil)
        let onDivider = ColumnDividers.hit(point.x, in: dividers) != nil
        cursor.update(overDivider: onDivider && reached && PointerCover.reaches(self, at: event.locationInWindow))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard event.trackingArea === hoverArea else { return }
        onHover?(nil)
        cursor.update(overDivider: false)
    }

    override func reloadData() {
        onLayoutChange?()
        super.reloadData()
    }

    override func reloadData(forRowIndexes rowIndexes: IndexSet, columnIndexes: IndexSet) {
        super.reloadData(forRowIndexes: rowIndexes, columnIndexes: columnIndexes)
        onRowsReloaded?(rowIndexes)
    }

    enum LabelMenu {
        case menu(NSMenu)
        case none
    }

    /// The row the open context menu belongs to, -1 for none.
    private(set) var menuRow = -1

    /// The row's menu is handed out here instead of by NSTableView, whose own handling outlines the clicked or selected rows in the system style the custom-drawn rows do not use.
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        menuRow = -1
        switch labelMenu?(point) {
        case .menu(let menu): return menu
        case .none?: return nil
        case nil:
            menuRow = row(at: point)
            return menuRow >= 0 ? menu : nil
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == KeyCode.escape, onCancel?() == true { return }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        if modifiers == .command, let key = event.specialKey, key == .upArrow || key == .downArrow, let onRelative {
            onRelative(key == .downArrow)
            return
        }
        super.keyDown(with: event)
    }

    /// Like a Finder list, a click into an inactive window already selects the row.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// NSTableView takes a click in a window that is not key yet as activation only, because it needs the window to become key. During such a click it claims not to, so the click selects as in a key window.
    /// An activating click arrives before the window is key. Outside that click the table still needs a key window, or it could not become first responder.
    private var isTakingFirstClick = false
    override var needsPanelToBecomeKey: Bool {
        !isTakingFirstClick && super.needsPanelToBecomeKey
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let divider = ColumnDividers.hit(point.x, in: dividers) else {
            if event.clickCount == 1, onPressLabels?(point) == true { return }
            let flags = event.modifierFlags.intersection([.command, .shift])
            if !flags.isEmpty, row(at: point) >= 0, onModifiedClick?(row(at: point), flags) == true { return }
            // As in Finder or Mail, a click on empty space keeps the selected commit and its details.
            guard row(at: point) >= 0 else {
                window?.makeFirstResponder(self)
                return
            }
            guard let window, !window.isKeyWindow else { return super.mouseDown(with: event) }
            // NSTableView makes itself first responder only for a click in a key window; the keyboard should follow a first click too.
            window.makeFirstResponder(self)
            isTakingFirstClick = true
            defer { isTakingFirstClick = false }
            super.mouseDown(with: event)
            return
        }
        if event.clickCount == 2, divider == .graph {
            onResetGraph?()
            return
        }
        ColumnDividers.followDrag(in: self) { onDrag?(divider, $0) }
    }
}

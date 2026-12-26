import GitBonsaiCore
import AppKit
import GitEngine
import TextViewerModel

/// What the "Diff" mode's stack asks of its owner for each hunk.
@MainActor
protocol DiffHunkStackDelegate: AnyObject {
    func content(ofHunk hunk: Int) -> TextViewer.Content
    /// Syntax colours of the hunk's lines, once they are known.
    func colours(ofHunk hunk: Int) -> [(line: Int, columns: Range<Int>, color: NSColor)]
    func configure(_ header: DiffHunkView, hunk: Int, selectedLines: IndexSet)
    func contextMenuItems(hunk: Int, selectedLines: IndexSet) -> [NSMenuItem]
    /// Shows more of gap `gap`: 0 is before the first hunk, the hunk count after the last.
    func expandGap(_ gap: Int, _ direction: DiffGaps.Direction)
    /// The lines took other places without new hunks, since the wrapping or the width changed.
    func linesRewrapped()
}

/// The "Diff" mode: notices about the file, then each hunk as its header and a selectable text viewer with its lines, with a low row over the unchanged lines left out before, between and after them.
/// The stack is the document of the scroll view around it and as wide as the longest line; the hunks stay in the visible width and take its sideways offset, so they all scroll sideways together and their buttons stay in view.
/// Only the hunks in view and a screen around them have views, unless `keepsAllHunks` (a file within the stack of files, whose own scroll view never scrolls vertically).
@MainActor
final class DiffHunkStack: NSView {
    weak var delegate: DiffHunkStackDelegate?
    var keepsAllHunks = false
    private(set) var notices: [String] = []
    /// The texts of each hunk's lines.
    private var lines: [[String]] = []
    /// Where each hunk's lines are, below its first one.
    private var linePositions: [LinePositions] = []
    /// Where long lines go on in a row below; a diff that wraps never scrolls sideways.
    var wrapping = TextViewer.Wrapping.none { didSet { if wrapping != oldValue { update() } } }
    /// The width of the text without wrapping: the longest line of all hunks and the room beside it.
    private var unwrappedTextWidth: CGFloat = 0
    private var offsets: [CGFloat] = []
    /// The views of the hunks in view and a screen around them, by hunk.
    private var hunkViews: [Int: DiffHunkSlot] = [:]
    /// Unchanged lines left out before each hunk and after the last; a gap has a row for each way it can grow, at the end of the hunk above and the start of the hunk below, or one that shows it whole.
    private var gaps: [Int?] = []
    private var gapRows: [GapRow] = []
    /// Each hunk's height with its gap rows, and where its lines start below its top.
    private var heights: [CGFloat] = []
    private var linesTops: [CGFloat] = []
    private var gapViews: [Int: DiffGapView] = [:]

    private struct GapRow {
        let gap: Int
        let direction: DiffGaps.Direction
        let y: CGFloat
    }
    /// Where the last hunk's lines end.
    private var hunksEnd: CGFloat = 0
    private(set) var contentHeight: CGFloat = 0
    /// Passed on to every hunk and the pinned header.
    var sideInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0) {
        didSet {
            hunkViews.values.forEach { $0.sideInsets = sideInsets }
            sticky.view.sideInsets = sideInsets
            noticeViews.forEach { $0.leadingInset = sideInsets.leading }
            gapViews.values.forEach { $0.leadingInset = sideInsets.leading }
            if wrapping != .none { update() }
        }
    }
    private var noticeViews: [DiffNoticeView] = []
    /// The hunk whose text is selected; only one hunk holds a selection at a time.
    private(set) var selectedHunk: Int?
    /// The hunk the single-key commands step to and act on; its header is marked.
    var currentHunk: Int? {
        didSet {
            for (hunk, slot) in hunkViews { slot.header.isCurrent = hunk == currentHunk }
            sticky.view.isCurrent = sticky.hunk != nil && sticky.hunk == currentHunk
        }
    }
    private var isSyncing = false
    private let sticky = DiffStickyHunkHeader()

    override var isFlipped: Bool { true }

    /// Takes the focus while the hunk view that had it goes away, so the diff's single-key commands keep working after a reload or a jump.
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    /// A selection dragged out of a hunk's text scrolls the diff. The clip view reaches under the panels beside it, so AppKit's own autoscroll would wait for the pointer to leave the window; the edges here are those of the hunks' visible text.
    override func autoscroll(with event: NSEvent) -> Bool {
        guard let scroll = enclosingScrollView else { return super.autoscroll(with: event) }
        let clip = scroll.contentView
        let visible = clip.bounds
        let point = convert(event.locationInWindow, from: nil)
        let left = visible.minX + sideInsets.leading + Self.gutterWidth
        let right = visible.maxX - sideInsets.trailing - scroll.contentInsets.right
        let dx = point.x < left ? point.x - left : point.x > right ? point.x - right : 0
        let dy = point.y < visible.minY ? point.y - visible.minY : point.y > visible.maxY ? point.y - visible.maxY : 0
        guard dx != 0 || dy != 0 else { return false }
        let target = clip.constrainBoundsRect(visible.offsetBy(dx: dx, dy: dy)).origin
        guard target != visible.origin else { return false }
        clip.scroll(to: target)
        scroll.reflectScrolledClipView(clip)
        return true
    }

    private var hasFocusInside: Bool {
        guard let focus = window?.firstResponder as? NSView else { return false }
        return focus !== self && focus.isDescendant(of: self)
    }

    static var gutterWidth: CGFloat { 2 * Theme.Diff.numberColumn + Theme.Diff.signColumn }

    /// Replaces every hunk; selections end. The same text read again, as when the app becomes active, keeps the hunks and their selection unless `force` (the lines are drawn differently).
    func reload(notices: [String], lines: [[String]], gaps: [Int?], force: Bool) {
        guard force || notices != self.notices || lines != self.lines || gaps != self.gaps else {
            update()
            // Hunk headers can move while their lines stay the same, such as after a change elsewhere in the file.
            reconfigureHeaders()
            recolour()
            return
        }
        self.lines = lines
        let keepsFocus = hasFocusInside
        hunkViews.values.forEach { $0.removeFromSuperview() }
        hunkViews = [:]
        gapViews.values.forEach { $0.removeFromSuperview() }
        gapViews = [:]
        selectedHunk = nil
        sticky.reset()
        noticeViews.forEach { $0.removeFromSuperview() }
        noticeViews = notices.map { text in
            let view = DiffNoticeView()
            view.text = text
            view.leadingInset = sideInsets.leading
            addSubview(view)
            return view
        }
        self.notices = notices
        unwrappedTextWidth = TextViewer.textWidth(ofLongest: lines.flatMap { $0 }) + 2 * Theme.TextViewer.textInset + Theme.Space.xl
        self.gaps = gaps.count == lines.count + 1 ? gaps : []
        placeHunks()
        currentHunk = HunkNavigation.kept(current: currentHunk, count: lines.count)
        if keepsFocus { window?.makeFirstResponder(self) }
        update()
    }

    /// Where everything is, from the notices to the last gap row, with the lines wrapped at the width there is now.
    private func placeHunks() {
        let wrapWidth = availableWrapWidth
        linePositions = lines.map { lines in
            guard let wrapWidth else { return LinePositions(lineCount: lines.count, rowHeight: Theme.TextViewer.lineHeight) }
            return LinePositions(TextDocument(lines: lines), wrappedAt: wrapWidth)
        }
        var y = CGFloat(notices.count) * Theme.Diff.noticeHeight
        gapRows = []
        linesTops = []
        heights = []
        // Each hunk grows up from a row between its header and first line, and down from a row after its last line.
        func place(_ gap: Int, _ direction: DiffGaps.Direction) {
            guard gaps.indices.contains(gap), gaps[gap] != 0 else { return }
            gapRows.append(GapRow(gap: gap, direction: direction, y: y))
            y += Theme.Diff.gapHeight
        }
        offsets = linePositions.enumerated().map { hunk, positions in
            let top = y
            y += Theme.Diff.hunkHeight
            place(hunk, .up)
            linesTops.append(y - top)
            y += positions.height
            place(hunk + 1, .down)
            heights.append(y - top)
            return top
        }
        hunksEnd = y
        contentHeight = y
    }

    // MARK: Wrapping

    /// The width there is for the lines now, the same for every hunk, which `linePositions` follow; nil without wrapping and while the diff has no room yet.
    private var availableWrapWidth: CGFloat? {
        guard wrapping != .none, let scroll = enclosingScrollView else { return nil }
        let width = if case .width(let width) = wrapping { width } else { scroll.contentView.bounds.width }
        let insets = scroll.contentInsets
        let room = width - insets.left - insets.right - sideInsets.leading - sideInsets.trailing - Self.gutterWidth - Theme.TextViewer.textInset
        return TextViewer.wrapWidth(inRoom: room)
    }

    /// Wraps every hunk at the width there is now; what is at the top of the view stays there.
    private func rewrap() {
        guard let clip = enclosingScrollView?.contentView else { return }
        let top = anchor(at: clip.bounds.minY)
        placeHunks()
        for (hunk, slot) in hunkViews { slot.viewer.wrapping = wrapping(ofHunk: hunk) }
        update()
        // The stack of files around keeps its own place.
        if !keepsAllHunks, let top {
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(max(top(), 0), max(0, contentHeight - clip.bounds.height))))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
        delegate?.linesRewrapped()
    }

    private func wrapping(ofHunk hunk: Int) -> TextViewer.Wrapping {
        linePositions[hunk].wrapWidth == nil ? .none : .counted(linePositions[hunk])
    }

    /// What is at `y` now, as a question for where it is later: a place in a line of a hunk, however the lines wrap by then. nil without hunks.
    func anchor(at y: CGFloat) -> (() -> CGFloat)? {
        let hunk = self.hunk(at: y)
        guard linePositions.indices.contains(hunk) else { return nil }
        let place = linePositions[hunk].place(at: y - linesOffset(ofHunk: hunk))
        return { self.linesOffset(ofHunk: hunk) + self.linePositions(ofHunk: hunk).y(of: place) }
    }

    func linePositions(ofHunk hunk: Int) -> LinePositions {
        linePositions.indices.contains(hunk) ? linePositions[hunk] : LinePositions(lineCount: 0, rowHeight: Theme.TextViewer.lineHeight)
    }

    /// Where a hunk's first line starts, below its header and gap row.
    func linesOffset(ofHunk hunk: Int) -> CGFloat {
        offsets.indices.contains(hunk) ? offsets[hunk] + linesTops[hunk] : 0
    }

    var hunkCount: Int { lines.count }

    func offset(ofHunk hunk: Int) -> CGFloat {
        offsets.indices.contains(hunk) ? offsets[hunk] : 0
    }

    /// The first hunk whose header or lines are at the top of `y`.
    func hunk(at y: CGFloat) -> Int {
        StickyHeaderLayout.section(at: y, offsets: offsets)
    }

    /// Follows the scroll view around it: the size of the document, which hunks have views, and their place in the visible width.
    func update() {
        guard let scroll = enclosingScrollView else { return }
        let wrapWidth = availableWrapWidth
        guard linePositions.allSatisfy({ $0.wrapWidth == wrapWidth }) else { return rewrap() }
        let clip = scroll.contentView
        // The overview ruler takes its strip as a content inset; a document as wide as the whole clip would scroll sideways by that strip.
        let insets = scroll.contentInsets
        let fitting = clip.bounds.width - insets.left - insets.right
        let size = NSSize(width: wrapWidth == nil ? max(fitting, sideInsets.leading + Self.gutterWidth + unwrappedTextWidth + sideInsets.trailing) : fitting, height: contentHeight)
        if frame.size != size { setFrameSize(size) }
        // A narrower document moves the clip view back inside it, so the visible rect is read only after the resize.
        let visible = clip.bounds
        let reach = keepsAllHunks ? bounds : visible.insetBy(dx: 0, dy: -visible.height)
        let wanted = Set(offsets.indices.filter { hunk in
            let rect = CGRect(x: 0, y: offsets[hunk], width: 1, height: heights[hunk])
            return rect.minY < reach.maxY && rect.maxY > reach.minY
        })
        for (hunk, slot) in hunkViews where !wanted.contains(hunk) && hunk != selectedHunk {
            if let focus = window?.firstResponder as? NSView, focus.isDescendant(of: slot) { window?.makeFirstResponder(self) }
            slot.removeFromSuperview()
            hunkViews[hunk] = nil
        }
        for hunk in wanted where hunkViews[hunk] == nil {
            hunkViews[hunk] = makeSlot(hunk)
        }
        let wantedRows = Set(gapRows.indices.filter { gapRows[$0].y < reach.maxY && gapRows[$0].y + Theme.Diff.gapHeight > reach.minY })
        for (row, view) in gapViews where !wantedRows.contains(row) {
            view.removeFromSuperview()
            gapViews[row] = nil
        }
        for row in wantedRows where gapViews[row] == nil {
            gapViews[row] = makeGapView(gapRows[row])
        }
        for (row, view) in gapViews {
            view.frame = CGRect(x: visible.minX, y: gapRows[row].y, width: visible.width, height: Theme.Diff.gapHeight)
        }
        for (index, view) in noticeViews.enumerated() {
            view.frame = CGRect(x: visible.minX, y: CGFloat(index) * Theme.Diff.noticeHeight, width: visible.width, height: Theme.Diff.noticeHeight)
        }
        isSyncing = true
        for (hunk, slot) in hunkViews {
            slot.linesTop = linesTops[hunk]
            slot.linesBottomInset = heights[hunk] - linesTops[hunk] - linePositions[hunk].height
            slot.frame = CGRect(x: visible.minX, y: offsets[hunk], width: visible.width, height: heights[hunk])
            slot.layoutSubtreeIfNeeded()
            slot.viewer.sidewaysOffset = visible.minX
            slot.viewer.textView.needsLayout = true
            slot.viewer.refresh()
        }
        isSyncing = false
        updateStickyHeader()
    }

    /// Pins the header of the hunk at the top of what is visible, also when a stack of files around scrolls instead of this stack's own scroll view.
    func updateStickyHeader() {
        guard let clip = enclosingScrollView?.contentView else { return }
        let visible = visibleRect
        let pin = visible.isEmpty ? nil : StickyHeaderLayout.pin(top: visible.minY, offsets: offsets, end: hunksEnd, headerHeight: Theme.Diff.hunkHeight)
        if pin != nil, subviews.last !== sticky.view { addSubview(sticky.view) }
        sticky.show(pin, x: clip.bounds.minX, width: clip.bounds.width, currentHunk: currentHunk, configure: configureSticky)
    }

    private func configureSticky(_ header: DiffHunkView, hunk: Int) {
        delegate?.configure(header, hunk: hunk, selectedLines: selectedLines(ofHunk: hunk))
    }

    /// The hunk whose header is pinned, for tests and the harness.
    var stickyHunk: Int? { sticky.hunk }
    var stickyHeader: DiffHunkView { sticky.view }

    private func makeSlot(_ hunk: Int) -> DiffHunkSlot {
        let slot = DiffHunkSlot()
        slot.sideInsets = sideInsets
        slot.viewer.wrapping = wrapping(ofHunk: hunk)
        slot.viewer.minimumTextWidth = unwrappedTextWidth - 2 * Theme.TextViewer.textInset
        if let delegate {
            slot.viewer.show(delegate.content(ofHunk: hunk))
            slot.viewer.colour(delegate.colours(ofHunk: hunk))
            delegate.configure(slot.header, hunk: hunk, selectedLines: [])
        }
        slot.header.isCurrent = hunk == currentHunk
        slot.viewer.onSelectionChange = { [weak self] _ in self?.selectionChanged(in: hunk) }
        slot.viewer.contextMenuItems = { [weak self, weak slot] clickedLine in
            guard let self, let slot else { return [] }
            return delegate?.contextMenuItems(hunk: hunk, selectedLines: Self.menuLines(selected: slot.viewer.linesWithSelectedText, clicked: clickedLine)) ?? []
        }
        slot.onSideways = { [weak self] x in self?.followSideways(x) }
        addSubview(slot)
        return slot
    }

    private func makeGapView(_ row: GapRow) -> DiffGapView {
        let view = DiffGapView()
        view.leadingInset = sideInsets.leading
        view.show(hidden: gaps[row.gap], direction: row.direction)
        view.onExpand = { [weak self] in self?.delegate?.expandGap(row.gap, row.direction) }
        // Over the room its hunk leaves for it; the pinned header is brought back on top when it moves.
        addSubview(view)
        return view
    }


    /// A right-click inside the selection acts on the selection; anywhere else on the clicked line alone, as if it were selected.
    static func menuLines(selected: IndexSet, clicked: Int?) -> IndexSet {
        guard let clicked, !selected.contains(clicked) else { return selected }
        return [clicked]
    }

    /// A drag that selects past the edge scrolls the hunk's own text; the scroll view around takes that offset over for all hunks.
    private func followSideways(_ x: CGFloat) {
        guard !isSyncing, let scroll = enclosingScrollView, scroll.contentView.bounds.minX != x else { return }
        scroll.contentView.scroll(to: NSPoint(x: x, y: scroll.contentView.bounds.minY))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func selectionChanged(in hunk: Int) {
        guard let slot = hunkViews[hunk] else { return }
        let lines = slot.viewer.linesWithSelectedText
        if !lines.isEmpty, selectedHunk != hunk {
            if let previous = selectedHunk, let other = hunkViews[previous] {
                other.viewer.clearSelection()
                delegate?.configure(other.header, hunk: previous, selectedLines: [])
            }
            selectedHunk = hunk
            currentHunk = hunk
        } else if lines.isEmpty, selectedHunk == hunk {
            selectedHunk = nil
        }
        delegate?.configure(slot.header, hunk: hunk, selectedLines: lines)
        sticky.reconfigure(configureSticky)
    }

    /// The lines of `hunk` with selected text.
    func selectedLines(ofHunk hunk: Int) -> IndexSet {
        hunkViews[hunk]?.viewer.linesWithSelectedText ?? []
    }

    /// Asks every hunk with a view to set up its header again, such as after the options changed.
    func reconfigureHeaders() {
        for (hunk, slot) in hunkViews {
            delegate?.configure(slot.header, hunk: hunk, selectedLines: slot.viewer.linesWithSelectedText)
        }
        sticky.reconfigure(configureSticky)
    }

    /// Colours the hunks with views again, once syntax colours are known.
    func recolour() {
        guard let delegate else { return }
        for (hunk, slot) in hunkViews { slot.viewer.colour(delegate.colours(ofHunk: hunk)) }
    }

    /// The viewer of a hunk, for tests and the harness.
    func viewer(ofHunk hunk: Int) -> TextViewer? { hunkViews[hunk]?.viewer }
    func header(ofHunk hunk: Int) -> DiffHunkView? { hunkViews[hunk]?.header }

    override func draw(_ dirtyRect: NSRect) {
        Theme.surface0.setFill()
        dirtyRect.fill()
    }
}

/// One hunk: its header and its lines.
@MainActor
final class DiffHunkSlot: NSView {
    let header = DiffHunkView()
    let viewer = TextViewer(placement: .hunk)
    var sideInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0) {
        didSet {
            header.sideInsets = sideInsets
            viewer.sideInsets = sideInsets
        }
    }
    var onSideways: ((CGFloat) -> Void)?
    /// Room above and below the lines for the hunk's gap rows; the lines fill the rest below the header.
    var linesTop: CGFloat = Theme.Diff.hunkHeight { didSet { placeParts() } }
    var linesBottomInset: CGFloat = 0 { didSet { placeParts() } }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        addSubview(viewer)
        addSubview(header)
        viewer.scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: viewer.scroll.contentView)
    }

    required init?(coder: NSCoder) { nil }

    override func resizeSubviews(withOldSize oldSize: NSSize) { placeParts() }

    private func placeParts() {
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Theme.Diff.hunkHeight)
        viewer.frame = CGRect(x: 0, y: linesTop, width: bounds.width, height: max(0, bounds.height - linesTop - linesBottomInset))
    }

    @objc private func scrolled() {
        onSideways?(viewer.sidewaysOffset)
    }
}

import GitBonsaiCore
import AppKit
import GitEngine

/// What the "Diff" mode's stack asks of its owner for each hunk.
@MainActor
protocol DiffHunkStackDelegate: AnyObject {
    func content(ofHunk hunk: Int) -> TextViewer.Content
    /// Syntax colours of the hunk's lines, once they are known.
    func colours(ofHunk hunk: Int) -> [(line: Int, columns: Range<Int>, color: NSColor)]
    func configure(_ header: DiffHunkView, hunk: Int, selectedLines: IndexSet)
    func contextMenuItems(hunk: Int, selectedLines: IndexSet) -> [NSMenuItem]
}

/// The "Diff" mode: notices about the file, then each hunk as its header and a selectable text viewer with its lines.
/// The stack is the document of the scroll view around it and as wide as the longest line; the hunks stay in the visible width and take its sideways offset, so they all scroll sideways together and their buttons stay in view.
/// Only the hunks in view and a screen around them have views, unless `keepsAllHunks` (a file within the stack of files, whose own scroll view never scrolls vertically).
@MainActor
final class DiffHunkStack: NSView {
    weak var delegate: DiffHunkStackDelegate?
    var keepsAllHunks = false
    private(set) var notices: [String] = []
    private var lineCounts: [Int] = []
    private var lines: [String] = []
    private var textWidth: CGFloat = 0
    private var offsets: [CGFloat] = []
    private var slots: [Int: DiffHunkSlot] = [:]
    /// Passed on to every hunk and the pinned header.
    var sideInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0) {
        didSet {
            slots.values.forEach { $0.sideInsets = sideInsets }
            sticky.view.sideInsets = sideInsets
            noticeViews.forEach { $0.leadingInset = sideInsets.leading }
        }
    }
    private var noticeViews: [DiffNoticeView] = []
    /// The hunk whose text is selected; only one hunk holds a selection at a time.
    private(set) var selectedHunk: Int?
    /// The hunk the single-key commands step to and act on; its header is marked.
    var currentHunk: Int? {
        didSet {
            for (hunk, slot) in slots { slot.header.isCurrent = hunk == currentHunk }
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

    private var hasFocusInside: Bool {
        guard let focus = window?.firstResponder as? NSView else { return false }
        return focus !== self && focus.isDescendant(of: self)
    }

    static var gutterWidth: CGFloat { 2 * Theme.Diff.numberColumn + Theme.Diff.signColumn }

    /// Replaces every hunk; selections end. The same text read again, as when the app becomes active, keeps the hunks and their selection unless `force` (the lines are drawn differently).
    func reload(notices: [String], lineCounts: [Int], lines: [String], force: Bool) {
        guard force || notices != self.notices || lineCounts != self.lineCounts || lines != self.lines else {
            update()
            // Hunk headers can move while their lines stay the same, such as after a change elsewhere in the file.
            reconfigureHeaders()
            recolour()
            return
        }
        self.lines = lines
        let keepsFocus = hasFocusInside
        slots.values.forEach { $0.removeFromSuperview() }
        slots = [:]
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
        self.lineCounts = lineCounts
        textWidth = TextViewer.textWidth(ofLongest: lines) + 2 * Theme.TextViewer.textInset + Theme.Space.xl
        var y = CGFloat(notices.count) * Theme.Diff.noticeHeight
        offsets = lineCounts.map { count in
            defer { y += Self.height(ofLines: count) }
            return y
        }
        currentHunk = HunkNavigation.kept(current: currentHunk, count: lineCounts.count)
        if keepsFocus { window?.makeFirstResponder(self) }
        update()
    }

    static func height(ofLines count: Int) -> CGFloat {
        Theme.Diff.hunkHeight + CGFloat(count) * Theme.TextViewer.lineHeight
    }

    var contentHeight: CGFloat {
        (offsets.last ?? CGFloat(notices.count) * Theme.Diff.noticeHeight) + (lineCounts.last.map(Self.height(ofLines:)) ?? 0)
    }

    var hunkCount: Int { lineCounts.count }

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
        let clip = scroll.contentView
        // The overview ruler takes its strip as a content inset; a document as wide as the whole clip would scroll sideways by that strip.
        let insets = scroll.contentInsets
        let fitting = clip.bounds.width - insets.left - insets.right
        let size = NSSize(width: max(fitting, sideInsets.leading + Self.gutterWidth + textWidth + sideInsets.trailing), height: contentHeight)
        if frame.size != size { setFrameSize(size) }
        // A narrower document moves the clip view back inside it, so the visible rect is read only after the resize.
        let visible = clip.bounds
        let reach = keepsAllHunks ? bounds : visible.insetBy(dx: 0, dy: -visible.height)
        let wanted = Set(offsets.indices.filter { hunk in
            let rect = CGRect(x: 0, y: offsets[hunk], width: 1, height: Self.height(ofLines: lineCounts[hunk]))
            return rect.minY < reach.maxY && rect.maxY > reach.minY
        })
        for (hunk, slot) in slots where !wanted.contains(hunk) && hunk != selectedHunk {
            if let focus = window?.firstResponder as? NSView, focus.isDescendant(of: slot) { window?.makeFirstResponder(self) }
            slot.removeFromSuperview()
            slots[hunk] = nil
        }
        for hunk in wanted where slots[hunk] == nil {
            slots[hunk] = makeSlot(hunk)
        }
        for (index, view) in noticeViews.enumerated() {
            view.frame = CGRect(x: visible.minX, y: CGFloat(index) * Theme.Diff.noticeHeight, width: visible.width, height: Theme.Diff.noticeHeight)
        }
        isSyncing = true
        for (hunk, slot) in slots {
            slot.frame = CGRect(x: visible.minX, y: offsets[hunk], width: visible.width, height: Self.height(ofLines: lineCounts[hunk]))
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
        let pin = visible.isEmpty ? nil : StickyHeaderLayout.pin(top: visible.minY, offsets: offsets, end: contentHeight, headerHeight: Theme.Diff.hunkHeight)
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
        slot.viewer.minimumTextWidth = textWidth - 2 * Theme.TextViewer.textInset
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
        guard let slot = slots[hunk] else { return }
        let lines = slot.viewer.linesWithSelectedText
        if !lines.isEmpty, selectedHunk != hunk {
            if let previous = selectedHunk, let other = slots[previous] {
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
        slots[hunk]?.viewer.linesWithSelectedText ?? []
    }

    /// Asks every hunk with a view to set up its header again, such as after the options changed.
    func reconfigureHeaders() {
        for (hunk, slot) in slots {
            delegate?.configure(slot.header, hunk: hunk, selectedLines: slot.viewer.linesWithSelectedText)
        }
        sticky.reconfigure(configureSticky)
    }

    /// Colours the hunks with views again, once syntax colours are known.
    func recolour() {
        guard let delegate else { return }
        for (hunk, slot) in slots { slot.viewer.colour(delegate.colours(ofHunk: hunk)) }
    }

    /// The viewer of a hunk, for tests and the harness.
    func viewer(ofHunk hunk: Int) -> TextViewer? { slots[hunk]?.viewer }
    func header(ofHunk hunk: Int) -> DiffHunkView? { slots[hunk]?.header }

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

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        header.autoresizingMask = [.width]
        viewer.autoresizingMask = [.width, .height]
        addSubview(viewer)
        addSubview(header)
        viewer.scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: viewer.scroll.contentView)
    }

    required init?(coder: NSCoder) { nil }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Theme.Diff.hunkHeight)
        viewer.frame = CGRect(x: 0, y: Theme.Diff.hunkHeight, width: bounds.width, height: max(0, bounds.height - Theme.Diff.hunkHeight))
    }

    @objc private func scrolled() {
        onSideways?(viewer.sidewaysOffset)
    }
}

import GitBonsaiCore
import AppKit
import QuartzCore

/// The widths the user gave the sidebar and the detail panel, and whether each is shown. One instance belongs to the window and is shared by every tab, so switching tabs keeps the panels where they were.
@MainActor
final class PanelWidths {
    private(set) var sidebar: CGFloat
    private(set) var detail: CGFloat
    /// Hidden panels keep their widths for when they come back.
    var showsSidebar: Bool { didSet { if showsSidebar != oldValue { onChange?() } } }
    var showsDetail: Bool { didSet { if showsDetail != oldValue { onChange?() } } }
    /// Called after a drag, a reset or a toggle changed the panels, to save them.
    var onChange: (() -> Void)?

    init(sidebar: CGFloat = Theme.Sidebar.defaultWidth, detail: CGFloat = Theme.Detail.defaultWidth, showsSidebar: Bool = true, showsDetail: Bool = true) {
        self.sidebar = sidebar.clamped(to: Theme.Sidebar.widths)
        self.detail = detail.clamped(to: Theme.Detail.widths)
        self.showsSidebar = showsSidebar
        self.showsDetail = showsDetail
    }

    func set(sidebar: CGFloat, detail: CGFloat) {
        let sidebar = sidebar.clamped(to: Theme.Sidebar.widths)
        let detail = detail.clamped(to: Theme.Detail.widths)
        guard sidebar != self.sidebar || detail != self.detail else { return }
        self.sidebar = sidebar
        self.detail = detail
        onChange?()
    }
}

/// Sidebar and detail panel floating over the history, with draggable dividers between them.
///
/// The panels keep the widths in `widths` and the history runs underneath both, learning how much of it they cover. A narrower window shrinks the history's visible part down to its minimum first and only then the panels down to theirs; a wider one gives the panels back their widths.
/// Dragging a divider past half a panel's minimum width collapses the panel, as `NSSplitView` collapsing does; its toggle brings it back. Panels slide in and out.
/// Frames are set directly and the dividers are tracked here: the history spans the whole width, and `NSSplitView` places a divider after each arranged subview, so it put the detail panel's divider at the window's edge.
final class PanelSplitView: NSView {
    var widths = PanelWidths() {
        didSet { settlePanels() }
    }
    /// Room the panels leave free at the bottom for the status bar; the history runs on underneath it.
    var bottomInset: CGFloat = 0 {
        didSet { if bottomInset != oldValue { layoutPanels() } }
    }

    private let sidebar: NSView
    private let history: NSView
    private let detail: NSView
    /// The history runs underneath both panels and learns how much of it they cover.
    var onHistoryInsets: ((CGFloat, CGFloat) -> Void)?
    /// Called when a panel is shown or hidden, by a toggle or a drag.
    var onVisibilityChange: (() -> Void)?

    /// How far each panel has slid in, from 0 (hidden) to 1 (shown).
    private var sidebarReveal: CGFloat = 1
    private var detailReveal: CGFloat = 1
    private var slide: (start: CFTimeInterval, from: (sidebar: CGFloat, detail: CGFloat))?
    private var link: CADisplayLink?
    /// While a divider is dragged: which, from where, and the width it has reached, which is saved only on release.
    private var drag: (divider: Int, startX: CGFloat, startWidth: CGFloat, width: CGFloat)?
    private var cursorAreas: [NSTrackingArea] = []

    init(sidebar: NSView, history: NSView, detail: NSView) {
        self.sidebar = sidebar
        self.history = history
        self.detail = detail
        super.init(frame: .zero)
        // The history lies underneath both panels, so their glass shadows fall onto it.
        for pane in [history, sidebar, detail] {
            pane.translatesAutoresizingMaskIntoConstraints = true
            addSubview(pane)
        }
    }

    required init?(coder: NSCoder) { nil }

    var showsSidebar: Bool { widths.showsSidebar }
    var showsDetail: Bool { widths.showsDetail }

    /// Shows or hides a side panel; the history takes or gives back its room.
    func toggleSidebar() {
        widths.showsSidebar.toggle()
        slidePanels()
    }

    func toggleDetail() {
        widths.showsDetail.toggle()
        slidePanels()
    }

    /// Where a divider sits, in this view's coordinates.
    private func dividerFrame(at index: Int) -> NSRect {
        let x = index == 0 ? sidebar.frame.maxX : detail.frame.minX - Theme.Panels.divider
        return NSRect(x: x, y: bottomInset, width: Theme.Panels.divider, height: bounds.height - bottomInset)
    }

    /// Where a divider can be grabbed: around its gap. A hidden panel has none; its toggle brings it back.
    private func grabZone(at index: Int) -> NSRect? {
        let shown = index == 0 ? widths.showsSidebar : widths.showsDetail
        guard shown else { return nil }
        return dividerFrame(at: index).insetBy(dx: -Theme.Panels.grab, dy: 0)
    }

    private func divider(at point: NSPoint) -> Int? {
        (0..<2).first { grabZone(at: $0)?.contains(point) ?? false }
    }

    // Every tab has its own split view; showing a tab lays it out with the panels another tab may have changed meanwhile.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { settlePanels() }
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        layoutPanels()
    }

    // MARK: Sliding

    /// Puts the panels where `widths` says, without sliding.
    private func settlePanels() {
        stopSliding()
        sidebarReveal = widths.showsSidebar ? 1 : 0
        detailReveal = widths.showsDetail ? 1 : 0
        layoutPanels()
        onVisibilityChange?()
    }

    /// Slides the panels towards what `widths` says, from wherever they are now.
    private func slidePanels() {
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return settlePanels() }
        onVisibilityChange?()
        slide = (CACurrentMediaTime(), (sidebarReveal, detailReveal))
        if link == nil {
            let link = displayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let slide else { return stopSliding() }
        let progress = min((CACurrentMediaTime() - slide.start) / Theme.Panels.slideDuration, 1)
        let eased = CGFloat(progress * progress * (3 - 2 * progress))
        sidebarReveal = slide.from.sidebar + ((widths.showsSidebar ? 1 : 0) - slide.from.sidebar) * eased
        detailReveal = slide.from.detail + ((widths.showsDetail ? 1 : 0) - slide.from.detail) * eased
        if progress >= 1 { stopSliding() }
        layoutPanels()
    }

    private func stopSliding() {
        slide = nil
        link?.invalidate()
        link = nil
    }

    // MARK: Layout

    /// A panel slides out by its own width past the window's edge; the history's insets follow it.
    private func layoutPanels() {
        guard bounds.width > 0 else { return }
        let gap = Theme.Panels.divider
        let available = bounds.width - 2 * gap
        let sidebarWish = drag?.divider == 0 ? drag?.width ?? widths.sidebar : widths.sidebar
        let detailWish = drag?.divider == 1 ? drag?.width ?? widths.detail : widths.detail
        let (fittedSidebar, fittedDetail) = Self.panelWidths(available: available, sidebar: sidebarReveal > 0 ? sidebarWish : 0, detail: detailReveal > 0 ? detailWish : 0)
        let sidebarWidth = fittedSidebar.rounded()
        let detailWidth = fittedDetail.rounded()
        let sidebarSlot = ((sidebarWidth + gap) * sidebarReveal).rounded()
        let detailSlot = ((detailWidth + gap) * detailReveal).rounded()
        let panelHeight = bounds.height - bottomInset
        sidebar.isHidden = sidebarReveal == 0
        detail.isHidden = detailReveal == 0
        sidebar.frame = NSRect(x: sidebarSlot - sidebarWidth - gap, y: bottomInset, width: sidebarWidth, height: panelHeight)
        detail.frame = NSRect(x: bounds.width - detailSlot + gap, y: bottomInset, width: detailWidth, height: panelHeight)
        history.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        onHistoryInsets?(sidebarSlot, detailSlot)
        updateTrackingAreas()
    }

    /// The panels' widths in `available` points: as wished while the history keeps its minimum, otherwise both give way in proportion to what they have above their minimums.
    private static func panelWidths(available: CGFloat, sidebar: CGFloat, detail: CGFloat) -> (CGFloat, CGFloat) {
        let missing = Theme.Window.historyMinimum + sidebar + detail - available
        guard missing > 0 else { return (sidebar, detail) }
        // A hidden panel passes 0 and has nothing to give.
        let sidebarSlack = max(sidebar - Theme.Sidebar.widths.lowerBound, 0)
        let detailSlack = max(detail - Theme.Detail.widths.lowerBound, 0)
        let slack = sidebarSlack + detailSlack
        guard slack > 0 else { return (sidebar, detail) }
        let share = min(missing / slack, 1)
        return (sidebar - sidebarSlack * share, detail - detailSlack * share)
    }

    // MARK: Dividers

    /// Dividers come first, so their grab zone reaches a little into the panels; then the panels, which lie over the history.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if bounds.contains(local), divider(at: local) != nil { return self }
        for panel in [sidebar, detail] where !panel.isHidden {
            if let hit = panel.hitTest(local) { return hit }
        }
        return super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in cursorAreas { removeTrackingArea(area) }
        cursorAreas = (0..<2).compactMap { grabZone(at: $0) }.map { NSTrackingArea(rect: $0, options: [.cursorUpdate, .activeInKeyWindow], owner: self) }
        for area in cursorAreas { addTrackingArea(area) }
    }

    override func cursorUpdate(with event: NSEvent) {
        guard divider(at: convert(event.locationInWindow, from: nil)) != nil else { return super.cursorUpdate(with: event) }
        NSCursor.columnResize(directions: .all).set()
    }

    /// A double click on a divider puts that panel back to its default width.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = divider(at: point) else { return super.mouseDown(with: event) }
        if event.clickCount == 2 {
            if index == 0 {
                widths.set(sidebar: Theme.Sidebar.defaultWidth, detail: widths.detail)
            } else {
                widths.set(sidebar: widths.sidebar, detail: Theme.Detail.defaultWidth)
            }
            layoutPanels()
            return
        }
        let width = index == 0 ? sidebar.frame.width : detail.frame.width
        drag = (index, point.x, width, width)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return super.mouseDragged(with: event) }
        let dx = convert(event.locationInWindow, from: nil).x - drag.startX
        let proposed = drag.startWidth + (drag.divider == 0 ? dx : -dx)
        let range = drag.divider == 0 ? Theme.Sidebar.widths : Theme.Detail.widths
        // Past half its minimum width the panel snaps shut, as NSSplitView collapses a subview.
        let shows = proposed >= range.lowerBound / 2
        let other = drag.divider == 0 ? detail : sidebar
        let otherSlot = other.isHidden ? 0 : other.frame.width + Theme.Panels.divider
        let room = bounds.width - otherSlot - Theme.Panels.divider - Theme.Window.historyMinimum
        // A drag that collapses the panel keeps the width it had before, for when the toggle brings it back.
        if shows { self.drag?.width = min(proposed, room).clamped(to: range) }
        let wasShown = drag.divider == 0 ? widths.showsSidebar : widths.showsDetail
        if shows != wasShown {
            if drag.divider == 0 { widths.showsSidebar = shows } else { widths.showsDetail = shows }
            slidePanels()
        } else if slide == nil {
            layoutPanels()
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return super.mouseUp(with: event) }
        self.drag = nil
        let shown = drag.divider == 0 ? widths.showsSidebar : widths.showsDetail
        guard shown else { return }
        if drag.divider == 0 { widths.set(sidebar: drag.width, detail: widths.detail) } else { widths.set(sidebar: widths.sidebar, detail: drag.width) }
        layoutPanels()
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

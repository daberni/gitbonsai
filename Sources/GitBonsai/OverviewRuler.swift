import GitBonsaiCore
import AppKit
import GitEngine
import TextViewerModel

/// Where the changed and conflicted lines of a document sit, as runs of rows; built once per diff or conflict, in time linear in its lines.
struct OverviewMarks: Equatable {
    enum Kind: Equatable {
        case added
        case removed
        case conflict
    }

    struct Run: Equatable {
        let kind: Kind
        /// Document coordinates, from the top.
        let minY: CGFloat
        let maxY: CGFloat
    }

    private(set) var runs: [Run] = []

    init() {}

    /// Appends a row; a row right below the last run of the same kind extends it.
    mutating func add(_ kind: Kind, minY: CGFloat, height: CGFloat) {
        if let last = runs.last, last.kind == kind, abs(last.maxY - minY) < 0.5 {
            runs[runs.count - 1] = Run(kind: kind, minY: last.minY, maxY: minY + height)
        } else {
            runs.append(Run(kind: kind, minY: minY, maxY: minY + height))
        }
    }

    /// The added and removed lines of `lines`, which start with line `first` of a text whose top is at `y`.
    mutating func add(_ lines: [DiffLine], from first: Int, of positions: LinePositions, at y: CGFloat) {
        for (index, line) in lines.enumerated() {
            let kind: Kind? = switch line.kind {
            case .removed: .removed
            case .added: .added
            case .context: nil
            }
            if let kind { add(kind, minY: y + positions.y(ofLine: first + index), height: positions.height(ofLine: first + index)) }
        }
    }
}

/// A strip beside a scroll view that shows the whole document at once: a mark for every run of changed or conflicted lines, under a native scroller's knob. It stands in for the scroll view's vertical scroller, which it hides.
/// An `NSScroller` inside it handles the knob: AppKit places it and sizes its length, and it drags as always. The strip draws the track, the marks and the knob itself as capsules of one width, the knob's that AppKit lays out in the system's scroller style, so they match the horizontal scroller: thin with overlay scrollers, wider with legacy ones. With overlay scrollers the strip is only as wide as its thin track and widens over the text while the pointer rests on it, as an overlay scroller does. A click in the track jumps there.
/// The track spans the clip view, so a document shorter than the scroll view keeps its scale and the marks sit beside their lines; a longer one is squeezed into the track.
@MainActor
final class OverviewRuler: NSView {
    var marks = OverviewMarks() {
        didSet { if marks != oldValue { reflect() } }
    }
    private weak var scroll: NSScrollView?
    private var width: NSLayoutConstraint?
    private var trailing: NSLayoutConstraint?
    /// Keeps the strip clear of a glass panel at the trailing side.
    var trailingInset: CGFloat = 0 { didSet { trailing?.constant = -trailingInset } }
    private var metrics = ScrollerMetrics.current
    /// The room the strip takes while the pointer is elsewhere.
    var restingWidth: CGFloat { metrics.rest }
    var onRestingWidthChange: (() -> Void)?
    private let knob = OverviewKnob()
    private let scroller = OverviewScroller(frame: NSRect(x: 0, y: 0, width: 17, height: 100))

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        scroller.ruler = self
        scroller.edge = metrics.edge
        // The strip draws the knob itself; a legacy scroller takes clicks and drags on all of its width, also where an overlay knob would be thin.
        scroller.scrollerStyle = .legacy
        scroller.isEnabled = true
        scroller.target = self
        scroller.action = #selector(scrolled(_:))
        addSubview(scroller)
        addSubview(knob)
        setAccessibilityElement(true)
        setAccessibilityRole(.scrollBar)
        setAccessibilityIdentifier("diff.overviewRuler")
        setAccessibilityLabel(String(localized: "diff.overview.label", defaultValue: "Overview of changes", bundle: .module, comment: "Accessibility label of the strip beside a diff that marks changed and conflicted lines"))
    }

    required init?(coder: NSCoder) { nil }

    /// Places the strip at the trailing edge of `container`, beside `neighbour`, the view that holds `scroll` or `scroll` itself; the caller leaves `neighbour`'s trailing edge unconstrained. `neighbour` reaches under the strip, as under an overlay scroller.
    func install(following scroll: NSScrollView, beside neighbour: NSView, in container: NSView) {
        self.scroll = scroll
        scroll.hasVerticalScroller = false
        defer { inset() }
        translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(self)
        let width = widthAnchor.constraint(equalToConstant: metrics.rest)
        // The text runs on under the strip, and the scroll view's inset lets its last column scroll out from behind it.
        let gutter = neighbour.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        scroll.automaticallyAdjustsContentInsets = false
        self.width = width
        let trailing = trailingAnchor.constraint(equalTo: container.trailingAnchor)
        self.trailing = trailing
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: scroll.topAnchor),
            bottomAnchor.constraint(equalTo: neighbour.bottomAnchor),
            trailing,
            width,
            gutter,
        ])
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(follow(_:)), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(follow(_:)), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        // The document takes its height after the file loads, without the clip view moving; the knob follows it.
        if let document = scroll.documentView {
            document.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(follow(_:)), name: NSView.frameDidChangeNotification, object: document)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(styleChanged(_:)), name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
    }

    private func inset() {
        scroll?.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: metrics.rest)
    }

    @objc private func styleChanged(_ notification: Notification) {
        metrics = .current
        scroller.edge = metrics.edge
        width?.constant = metrics.rest
        inset()
        onRestingWidthChange?()
        revealKnob()
        needsLayout = true
        needsDisplay = true
    }

    @objc private func follow(_ notification: Notification) {
        placeScroller()
        // A new file or vertical position flashes the knob, as AppKit flashes its overlay scrollers; scrolling sideways leaves it.
        let vertical = [scroll?.contentView.bounds.minY ?? 0, visibleHeight, documentHeight]
        guard vertical != lastVertical else { return }
        lastVertical = vertical
        revealKnob()
    }

    private var fade: Timer?
    /// Snapshot tests turn the flash off so the knob is at rest at once instead of after its linger and fade.
    static var flashesKnob = true
    private var lastVertical: [CGFloat] = []

    /// With overlay scrollers the knob shows while the view scrolls or the pointer rests on the strip and fades out after, as AppKit's own overlay knob does; legacy scrollers keep it.
    private func revealKnob() {
        fade?.invalidate()
        knob.alphaValue = 1
        guard metrics.style == .overlay, !hovering else { return }
        guard Self.flashesKnob else {
            knob.alphaValue = 0
            width?.constant = metrics.rest
            return
        }
        fade = Timer.scheduledTimer(withTimeInterval: Theme.Overview.knobLinger, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.settle() }
        }
    }

    /// The knob fades and a widened strip narrows together, as an overlay scroller does.
    private func settle() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Theme.Overview.knobFade
            context.allowsImplicitAnimation = true
            knob.animator().alphaValue = 0
            width?.animator().constant = metrics.rest
            superview?.layoutSubtreeIfNeeded()
        }
    }

    private var hovering = false

    /// The area follows the strip as it widens. Its visible rect would reach over the whole text beside it, so the area takes the bounds, and a new size renews it: AppKit renews areas only when the visible rect changes.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateTrackingAreas()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        guard !hovering else { return }
        hovering = true
        revealKnob()
        guard metrics.style == .overlay else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Theme.Overview.knobFade
            context.allowsImplicitAnimation = true
            width?.animator().constant = metrics.hovered
            superview?.layoutSubtreeIfNeeded()
        }
    }

    override func mouseExited(with event: NSEvent) {
        // Replacing the area as the strip widens reports an exit while the pointer is still on it.
        guard !bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        hovering = false
        revealKnob()
    }

    private var documentHeight: CGFloat { scroll?.documentView?.frame.height ?? 0 }
    private var visibleHeight: CGFloat { scroll?.contentView.bounds.height ?? 0 }

    /// The scroller spans the clip view's height, below any header beside it and above a horizontal scroller.
    override func layout() {
        super.layout()
        placeScroller()
    }

    /// Sets the scroller's frame directly: the clip view changes while the window lays out, and asking for another layout pass then would leave the views beside it unlaid.
    private func placeScroller() {
        guard let clip = scroll?.contentView, clip.window != nil, clip.window === window else { return }
        let frame = convert(clip.bounds, from: clip)
        let track = NSRect(x: 0, y: frame.minY, width: bounds.width, height: frame.height).intersection(bounds)
        // Before the first layout the strip and the clip view do not overlap, and the null rect of an empty intersection is infinite.
        scroller.frame = track.isNull ? .zero : track
        reflect()
    }

    /// Hands the scroll position to the knob, as a scroll view does with its own scroller.
    private func reflect() {
        let visible = visibleHeight
        let scrollable = documentHeight - visible
        scroller.knobProportion = documentHeight > 0 ? min(1, visible / documentHeight) : 1
        scroller.doubleValue = scrollable > 0 ? Double(min(max((scroll?.contentView.bounds.minY ?? 0) / scrollable, 0), 1)) : 0
        let track = convert(scroller.track, from: scroller)
        let place = convert(scroller.rect(for: .knob), from: scroller)
        knob.frame = scroller.knobProportion < 1 ? NSRect(x: track.minX, y: place.minY, width: track.width, height: place.height) : .zero
        needsDisplay = true
    }

    /// Points of a track `height` tall per point of the document.
    func scale(forHeight height: CGFloat) -> CGFloat {
        let span = max(documentHeight, visibleHeight)
        return span > 0 ? height / span : 0
    }

    static func color(of kind: OverviewMarks.Kind) -> NSColor {
        switch kind {
        case .added: Theme.moss
        case .removed: Theme.persimmon
        case .conflict: MergeColumnView.color(of: .conflict)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // No background: the text under the strip shows around its track, as around an overlay scroller.
        let track = convert(scroller.track, from: scroller)
        guard track.height > 0 else { return }
        let capsule = NSBezierPath(roundedRect: track, xRadius: track.width / 2, yRadius: track.width / 2)
        // The track is opaque, so the marks in it stay clear over any text.
        Theme.surface0.setFill()
        capsule.fill()
        Theme.ink.withAlphaComponent(Theme.Overview.trackWash).setFill()
        capsule.fill()
        NSGraphicsContext.saveGraphicsState()
        capsule.addClip()
        drawMarks(in: convert(scroller.markArea, from: scroller), track: track, dirtyRect: track)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Runs that fall on the same points merge into one rect per kind, so a diff of any length draws at most a few rects per point of height. The document spreads over `area`; a mark that touches either end of it stretches over the rounded end of `track` beyond.
    func drawMarks(in area: NSRect, track: NSRect, dirtyRect: NSRect) {
        let scale = scale(forHeight: area.height)
        guard scale > 0 else { return }
        var pending: (kind: OverviewMarks.Kind, rect: NSRect)?
        func flush() {
            guard let (kind, rect: merged) = pending else { return }
            pending = nil
            var rect = merged
            if rect.minY <= area.minY { rect = NSRect(x: rect.minX, y: track.minY, width: rect.width, height: rect.maxY - track.minY) }
            if rect.maxY >= area.maxY { rect.size.height = track.maxY - rect.minY }
            guard rect.intersects(dirtyRect) else { return }
            Self.color(of: kind).withAlphaComponent(Theme.Overview.markTint).setFill()
            rect.fill()
        }
        for run in marks.runs {
            let height = max(Theme.Overview.minimumMark, ((run.maxY - run.minY) * scale).rounded())
            let minY = min(area.minY + (run.minY * scale).rounded(.down), area.maxY - height)
            var rect = NSRect(x: area.minX, y: minY, width: area.width, height: height)
            if let current = pending, rect.minY <= current.rect.maxY {
                if current.kind == run.kind {
                    pending = (run.kind, current.rect.union(rect))
                    continue
                }
                // A mark of another kind starts where the one above ends, so neighbours never draw over each other.
                rect.origin.y = current.rect.maxY
            }
            flush()
            pending = (run.kind, rect)
        }
        flush()
    }

    /// The knob was dragged: scroll to its position.
    @objc private func scrolled(_ sender: NSScroller) {
        guard let scroll else { return }
        let clip = scroll.contentView
        let top = CGFloat(sender.doubleValue) * max(0, documentHeight - clip.bounds.height)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top))
        scroll.reflectScrolledClipView(clip)
    }

    /// Centres the document point under `y` of the strip in the scroll view, kept inside the document.
    func scroll(toStripY y: CGFloat) {
        let area = convert(scroller.markArea, from: scroller)
        scroll(toFraction: area.height > 0 ? (y - area.minY) / area.height : 0, trackHeight: area.height)
    }

    /// Centres the document point at `fraction` of a track `trackHeight` tall, kept inside the document.
    func scroll(toFraction fraction: CGFloat, trackHeight: CGFloat) {
        let scale = scale(forHeight: trackHeight)
        guard scale > 0, let scroll else { return }
        let clip = scroll.contentView
        let target = fraction * trackHeight / scale - clip.bounds.height / 2
        let top = min(max(0, target), max(0, documentHeight - clip.bounds.height))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top))
        scroll.reflectScrolledClipView(clip)
    }
}

/// The native knob and track with the overview's marks between them. A click in the track beside the knob jumps there instead of paging.
@MainActor
final class OverviewScroller: NSScroller {
    weak var ruler: OverviewRuler?

    /// The space AppKit leaves between the knob and the scroller's edge, on both sides of the track.
    var edge: CGFloat = 0

    /// The track the marks sit in: AppKit's slot along the scroller, across the strip between its edges.
    var track: NSRect {
        let slot = rect(for: .knobSlot)
        return NSRect(x: edge, y: slot.minY, width: max(0, bounds.width - 2 * edge), height: slot.height)
    }

    /// The part of the track the document spreads over: its straight part, without the rounded ends.
    var markArea: NSRect { track.insetBy(dx: 0, dy: track.width / 2) }

    override var isOpaque: Bool { false }

    /// The strip draws the track and the marks behind the scroller.
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    /// The strip's own knob view draws the knob: AppKit draws an overlay knob only inside a scroll view.
    override func drawKnob() {}

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let part = testPart(point)
        guard let ruler, part == .decrementPage || part == .incrementPage else { return super.mouseDown(with: event) }
        let area = markArea
        ruler.scroll(toFraction: area.height > 0 ? (point.y - area.minY) / area.height : 0, trackHeight: area.height)
    }
}

/// The knob over the strip's track, a capsule that fades with overlay scrollers; clicks pass through to the scroller below.
@MainActor
final class OverviewKnob: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        Theme.ink.withAlphaComponent(Theme.Overview.knobAlpha).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.width / 2, yRadius: bounds.width / 2).fill()
    }
}

/// The sizes of the strip, read from scrollers AppKit lays out in the system's style and in legacy style.
struct ScrollerMetrics {
    let style: NSScroller.Style
    /// Between the knob and the scroller's edge.
    let edge: CGFloat
    /// The strip's width at rest: AppKit's knob in the system style with its edges.
    let rest: CGFloat
    /// The strip's width under the pointer: AppKit's legacy knob, as wide as an overlay knob grows.
    let hovered: CGFloat

    @MainActor static var current: ScrollerMetrics {
        let style = NSScroller.preferredScrollerStyle
        let knob = knobRect(style)
        let edge = NSScroller.scrollerWidth(for: .regular, scrollerStyle: style) - knob.maxX
        let thick = style == .overlay ? knobRect(.legacy).width : knob.width
        return ScrollerMetrics(style: style, edge: edge, rest: knob.width + 2 * edge, hovered: thick + 2 * edge)
    }

    @MainActor private static func knobRect(_ style: NSScroller.Style) -> NSRect {
        let scroller = NSScroller(frame: NSRect(x: 0, y: 0, width: NSScroller.scrollerWidth(for: .regular, scrollerStyle: style), height: 100))
        scroller.scrollerStyle = style
        scroller.knobProportion = 0.5
        return scroller.rect(for: .knob)
    }
}

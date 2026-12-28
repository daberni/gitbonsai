import GitBonsaiCore
import AppKit
import GitEngine
import TextViewerModel

/// The old and the new version of hunks beside each other, over the room the main text keeps for them, with a band from each change to its counterpart. Outside that room the main text shows through and takes the mouse.
/// Both sides follow the main text as it scrolls. Where a change is longer on one side, the other one waits, so the text below it stands side by side again.
@MainActor
final class DiffSidesView: NSView {
    let old = DiffPane()
    let new = DiffPane()
    /// The user scrolled one of the sides to a place of the text.
    var onScroll: ((CGFloat) -> Void)?
    /// Takes the scrolling over what is no text.
    weak var scroll: NSScrollView?
    /// Room at the sides that glass panels and the overview strip cover.
    var sideInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0) {
        didSet { if sideInsets != oldValue { needsLayout = true } }
    }
    var wrapsLines = false {
        didSet { adjusting { panes.forEach { $0.viewer.wrapsLines = wrapsLines } } }
    }
    private(set) var sides: DiffSides?

    private let bands = DiffBandsView()
    /// Where the room of each pair starts in the main text, and how tall that text is.
    private var tops: [CGFloat] = []
    private var height: CGFloat = 0
    private var slides: [DiffSlide] = []
    /// The pair at the top of the view and how far its shorter side is moved down.
    private var sliding = (pair: 0, shift: CGFloat(0))
    /// The sides move because the view moves them, not the user.
    private var isAdjusting = false

    override var isFlipped: Bool { true }
    private var panes: [DiffPane] { [old, new] }

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        bands.sidesView = self
        for (pane, identifier) in [(old, "diff.old"), (new, "diff.new")] {
            let viewer = pane.viewer
            viewer.drawsGround = false
            viewer.textView.setAccessibilityIdentifier(identifier)
            viewer.scroll.hasVerticalScroller = false
            viewer.scroll.verticalScrollElasticity = .none
            // A legacy scroller would take room from the text of one side only.
            viewer.scroll.scrollerStyle = .overlay
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification, object: viewer.scroll.contentView)
        }
        old.viewer.textView.label = String(localized: "diff.sides.old.accessibility.label", defaultValue: "Old version", bundle: .module, comment: "Accessibility label of the left text of a side-by-side diff")
        new.viewer.textView.label = String(localized: "diff.sides.new.accessibility.label", defaultValue: "New version", bundle: .module, comment: "Accessibility label of the right text of a side-by-side diff")
        // The old version has the unchanged lines too; a search counts them once.
        old.viewer.isSearched = { [weak old] in old?.column?.line($0)?.kind == .removed }

        for view in [old.viewer, bands, new.viewer] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func pane(_ side: DiffColumn.Side) -> DiffPane { side == .old ? old : new }

    // MARK: Layout

    override func layout() {
        super.layout()
        adjusting {
            let text = max(bounds.width - sideInsets.leading - sideInsets.trailing - Theme.Diff.bandWidth, 0)
            let half = (text / 2).rounded(.down)
            old.viewer.sideInsets.leading = sideInsets.leading
            new.viewer.sideInsets.trailing = sideInsets.trailing
            old.viewer.frame = CGRect(x: 0, y: 0, width: sideInsets.leading + half, height: bounds.height)
            bands.frame = CGRect(x: old.viewer.frame.maxX, y: 0, width: text - 2 * half + Theme.Diff.bandWidth, height: bounds.height)
            new.viewer.frame = CGRect(x: bands.frame.maxX, y: 0, width: max(bounds.width - bands.frame.maxX, 0), height: bounds.height)
            // The wrapping follows the width at once, so the heights can be asked for.
            panes.forEach { $0.viewer.layoutSubtreeIfNeeded() }
        }
    }

    private func adjusting(_ change: () -> Void) {
        let wasAdjusting = isAdjusting
        isAdjusting = true
        change()
        isAdjusting = wasAdjusting
    }

    // MARK: Showing

    func show(_ sides: DiffSides) {
        self.sides = sides
        tops = []
        adjusting {
            old.show(sides.old, spacers: spacers(of: .old))
            new.show(sides.new, spacers: spacers(of: .new))
            layoutSubtreeIfNeeded()
            panes.forEach { $0.viewer.layoutSubtreeIfNeeded() }
        }
    }

    /// Forgets the pairs and what is selected in them, before the main text they were placed in is replaced.
    func clear() {
        panes.forEach { $0.viewer.clearSelection() }
        sides = nil
        tops = []
        slides = []
        sliding = (0, 0)
    }

    /// The same text was read again.
    func take(_ sides: DiffSides) {
        self.sides = sides
        old.take(sides.old)
        new.take(sides.new)
    }

    /// The room each pair needs.
    var pairHeights: [CGFloat] {
        guard let sides else { return [] }
        return sides.pairs.indices.map { pair in
            let heights = sides.heights(ofPair: pair, old: old.viewer.linePositions, new: new.viewer.linePositions)
            return max(heights.old, heights.new)
        }
    }

    /// Puts the pairs where the main text keeps room for them.
    func place(at tops: [CGFloat], height: CGFloat) {
        guard let sides else { return }
        let (oldPositions, newPositions) = (old.viewer.linePositions, new.viewer.linePositions)
        self.tops = tops
        self.height = height
        slides = sides.pairs.indices.map { pair in
            DiffSlide(heights: sides.heights(ofPair: pair, old: oldPositions, new: newPositions), changes: sides.changes(ofPair: pair, old: oldPositions, new: newPositions))
        }
        sliding = (0, 0)
        adjusting {
            for side in [DiffColumn.Side.old, .new] { pane(side).viewer.resize(spacers: spacers(of: side)) }
        }
    }

    /// Each spacer reaches from the end of the pair above to its own pair; a side moved down takes the room from the spacer below, so nothing else moves.
    private func spacers(of side: DiffColumn.Side) -> [(line: Int, height: CGFloat)] {
        guard let sides else { return [] }
        let column = sides.column(side)
        let positions = pane(side).viewer.linePositions
        var end: CGFloat = 0
        var spacers: [(line: Int, height: CGFloat)] = []
        for (pair, block) in column.blocks.enumerated() {
            guard tops.indices.contains(pair) else {
                spacers.append((block.lines.lowerBound - 1, Theme.TextViewer.lineHeight))
                continue
            }
            let top = tops[pair] + shift(ofPair: pair, on: side)
            spacers.append((block.lines.lowerBound - 1, top - end))
            end = top + positions.height(ofLines: block.lines)
        }
        // A line without any height could not be told from the next one.
        spacers.append((column.lineCount - 1, max(height - end, 1)))
        return spacers
    }

    private func shift(ofPair pair: Int, on side: DiffColumn.Side) -> CGFloat {
        pair == sliding.pair && slides.indices.contains(pair) && slides[pair].side == side ? sliding.shift : 0
    }

    // MARK: Scrolling

    /// Moves the sides to where the main text is scrolled.
    func follow(top: CGFloat) {
        guard !tops.isEmpty else { return }
        adjusting {
            let pair = Ascending.last(tops.count) { tops[$0] < top + Theme.Diff.hunkHeight } ?? 0
            slide(pair, to: shift(ofPair: pair, top: top))
            for pane in panes {
                let clip = pane.viewer.scroll.contentView
                guard clip.bounds.minY != top else { continue }
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top))
                pane.viewer.scroll.reflectScrolledClipView(clip)
            }
        }
        needsDisplay = true
        bands.needsDisplay = true
    }

    /// The pinned header covers the lines above the ones that wait. The first line never leaves the hunk's header further than the text is scrolled below it.
    private func shift(ofPair pair: Int, top: CGFloat) -> CGFloat {
        let passed = top + Theme.Diff.hunkHeight - tops[pair]
        guard passed > 0 else { return 0 }
        let waiting = passed + CGFloat(Theme.Diff.linesAboveWaiting) * Theme.TextViewer.lineHeight
        return min(slides[pair].shift(at: waiting), passed)
    }

    private func slide(_ pair: Int, to shift: CGFloat) {
        guard sliding != (pair, shift) else { return }
        let moved = Set([sliding, (pair, shift)].filter { $0.shift != 0 }.map { slides[$0.pair].side })
        sliding = (pair, shift)
        for side in moved { pane(side).viewer.resize(spacers: spacers(of: side)) }
    }

    @objc private func scrolled(_ notification: Notification) {
        guard !isAdjusting, let source = panes.first(where: { $0.viewer.scroll.contentView === notification.object as AnyObject }) else { return }
        let origin = source.viewer.scroll.contentView.bounds.origin
        adjusting {
            for pane in panes where pane !== source {
                let viewer = pane.viewer
                let furthest = max(viewer.textView.frame.width - viewer.scroll.contentView.bounds.width, 0)
                viewer.scrollText(to: viewer.topOffset, sideways: min(max(origin.x, 0), furthest))
            }
        }
        if let top = sides == nil ? nil : origin.y { onScroll?(top) }
    }

    func scrollToLeadingEdge() {
        adjusting { panes.forEach { $0.viewer.scrollText(to: $0.viewer.topOffset, sideways: 0) } }
    }

    override func scrollWheel(with event: NSEvent) { scroll?.scrollWheel(with: event) }

    // MARK: Places

    /// A place in a side's text that stays the same when its lines wrap at another width.
    struct Anchor {
        fileprivate let side: DiffColumn.Side
        fileprivate let pair: Int
        fileprivate let place: LinePositions.Place
    }

    /// What is at the top of the view, when that is a pair.
    func anchor(at top: CGFloat) -> Anchor? {
        guard let pair = Ascending.last(tops.count, where: { tops[$0] <= top }) else { return nil }
        // The longer side stands where the main text has it.
        let side: DiffColumn.Side = slides[pair].side == .old ? .new : .old
        let positions = pane(side).viewer.linePositions
        guard top < tops[pair] + positions.height(ofLines: pane(side).column!.blocks[pair].lines) else { return nil }
        return Anchor(side: side, pair: pair, place: positions.place(at: top))
    }

    func top(of anchor: Anchor) -> CGFloat {
        top(showing: pane(anchor.side).viewer.linePositions.y(of: anchor.place), ofPair: anchor.pair, on: anchor.side, at: 0)
    }

    /// Where the main text has to be scrolled to for a line of a side to stand `distance` below the top.
    func top(showing line: Int, on side: DiffColumn.Side, at distance: CGFloat) -> CGFloat? {
        guard let pair = sides?.column(side).blocks.firstIndex(where: { $0.lines.contains(line) }) else { return nil }
        return top(showing: pane(side).viewer.linePositions.y(ofLine: line), ofPair: pair, on: side, at: distance)
    }

    /// A waiting side moves with the scroll position asked for, so the position is searched for between the ends its room allows.
    private func top(showing y: CGFloat, ofPair pair: Int, on side: DiffColumn.Side, at distance: CGFloat) -> CGFloat {
        let resting = y - shift(ofPair: pair, on: side) - distance
        guard slides[pair].side == side else { return resting }
        var low = resting
        var high = resting + slides[pair].shift(at: .greatestFiniteMagnitude)
        while high - low > 0.5 {
            let middle = (low + high) / 2
            if middle - shift(ofPair: pair, top: middle) < resting { low = middle } else { high = middle }
        }
        return high
    }

    // MARK: The room of the pairs

    /// The pairs in view with their room in this view's coordinates.
    fileprivate var visiblePairs: [(pair: Int, rect: CGRect)] {
        guard sides != nil, !tops.isEmpty else { return [] }
        let top = old.viewer.topOffset
        var pair = Ascending.last(tops.count) { tops[$0] <= top } ?? 0
        var result: [(Int, CGRect)] = []
        while pair < tops.count, tops[pair] < top + bounds.height {
            let height = tops[pair] - top + self.height(ofPair: pair)
            if height > 0 { result.append((pair, CGRect(x: 0, y: tops[pair] - top, width: bounds.width, height: self.height(ofPair: pair)))) }
            pair += 1
        }
        return result
    }

    private func height(ofPair pair: Int) -> CGFloat {
        panes.map { $0.viewer.linePositions.height(ofLines: $0.column!.blocks[pair].lines) }.max()!
    }

    /// The room in view, over which the pointer is not the main text's.
    var coveredRects: [CGRect] { visiblePairs.map(\.rect) }

    /// Leaves the pointer to the sides only in their own room, and not under the `views` over it.
    func keepPointer(from views: [NSView]) {
        var rects: [CGRect] = []
        var end = bounds.minY
        for (_, rect) in visiblePairs {
            rects.append(CGRect(x: 0, y: end, width: bounds.width, height: max(rect.minY - end, 0)))
            end = rect.maxY
        }
        rects.append(CGRect(x: 0, y: end, width: bounds.width, height: max(bounds.maxY - end, 0)))
        rects += views.map { convert($0.bounds, from: $0) }
        for pane in panes { pane.viewer.coveredRects = rects.map { pane.viewer.textView.convert($0, from: self) } }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let place = superview.map { convert(point, from: $0) } ?? point
        return visiblePairs.contains { $0.rect.contains(place) } ? super.hitTest(point) : nil
    }

    /// The ground of the texts and their numbers, in the pairs' room alone.
    override func draw(_ dirtyRect: NSRect) {
        for (_, rect) in visiblePairs {
            Theme.surface0.setFill()
            rect.fill()
            Theme.surface1.setFill()
            for pane in panes {
                let gutter = pane.viewer.convert(pane.viewer.gutter.frame, to: self)
                CGRect(x: pane.viewer.frame.minX, y: rect.minY, width: gutter.maxX - pane.viewer.frame.minX, height: rect.height).fill()
            }
        }
    }
}

/// The strip between the two versions with a band for each change in view. Each end of a band has the colour of what it meets: the old line's wash, the new line's gutter, or the hairline where a side has no lines.
private final class DiffBandsView: NSView {
    weak var sidesView: DiffSidesView?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let sidesView, let sides = sidesView.sides else { return }
        for (pair, rect) in sidesView.visiblePairs {
            Theme.surface1.setFill()
            CGRect(x: 0, y: rect.minY, width: bounds.width, height: rect.height).fill()
            for change in sides.changedLines(ofPair: pair) {
                let old = end(at: change.old, in: sidesView.old.viewer)
                let new = end(at: change.new, in: sidesView.new.viewer)
                guard max(old.bottom, new.bottom) >= 0, min(old.top, new.top) <= bounds.maxY else { continue }
                let path = NSBezierPath.band(from: (bounds.minX, old.top, old.bottom), to: (bounds.maxX, new.top, new.bottom))
                gradient(from: change.old, to: change.new)?.draw(in: path, angle: 0)
            }
        }
    }

    private func gradient(from old: Range<Int>, to new: Range<Int>) -> NSGradient? {
        let removed = Theme.persimmon.withAlphaComponent(Theme.Diff.lineTint)
        let added = Theme.moss.withAlphaComponent(Theme.Diff.numberTint)
        // The stronger hairline fades into the wash while the band is still narrow.
        if old.isEmpty { return NSGradient(colorsAndLocations: (Theme.moss.withAlphaComponent(Theme.Diff.bandEdge), 0), (added, Theme.Diff.bandTaper), (added, 1)) }
        if new.isEmpty { return NSGradient(colorsAndLocations: (removed, 0), (removed, 1 - Theme.Diff.bandTaper), (Theme.persimmon.withAlphaComponent(Theme.Diff.bandEdge), 1)) }
        return NSGradient(starting: removed, ending: added)
    }

    /// Where a band meets a side: its lines, or the hairline between two of them.
    private func end(at lines: Range<Int>, in viewer: TextViewer) -> (top: CGFloat, bottom: CGFloat) {
        let top = viewer.linePositions.y(ofLine: lines.lowerBound) - viewer.topOffset
        let bottom = viewer.linePositions.y(ofLine: lines.upperBound) - viewer.topOffset
        let hairline = lines.isEmpty ? Theme.Stroke.hairline / 2 : 0
        return (top - hairline, bottom + hairline)
    }
}

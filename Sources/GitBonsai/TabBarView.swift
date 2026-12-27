import GitBonsaiCore
import AppKit

/// The title row: one tab per repository next to the traffic lights, then the button that opens another one.
/// The active tab takes the toolbar's color and flares into it at the bottom; the row itself stays in the window color.
final class TabBarView: NSView, NSViewToolTipOwner {
    struct Item: Equatable {
        let title: String
        let toolTip: String?
        /// The tab's folder could not be opened.
        var hasFailed = false
        /// A fetch runs in the tab's repository.
        var isFetching = false
        /// How far it has come; nil while git reports no share yet.
        var fetchProgress: Double?

        fileprivate var withoutProgress: Item {
            var item = self
            item.fetchProgress = nil
            return item
        }
    }

    static let height = Theme.Window.titleRow
    private typealias M = Theme.Tabs
    /// Length of a corner's curve handles as a fraction of its radius; close to a circular arc.
    private static let cornerHandle: CGFloat = 0.45

    var items: [Item] = [] {
        didSet {
            guard items != oldValue else { return }
            // Progress alone moves only the glows; the tabs need no new layout or drawing for it.
            if items.map(\.withoutProgress) == oldValue.map(\.withoutProgress) { return updateGlowProgress() }
            needsLayout = true
            needsDisplay = true
        }
    }
    /// Layout as well, since the fetch glow takes the active or the background outline.
    var activeIndex = 0 { didSet { needsLayout = true; needsDisplay = true } }
    /// Room for the traffic lights; less in full screen, where they are gone.
    var leadingInset: CGFloat = 0 { didSet { if leadingInset != oldValue { needsLayout = true; needsDisplay = true } } }
    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onNew: (() -> Void)?
    /// A dragged tab passed the middle of its neighbour; the two swap places.
    var onMove: ((_ from: Int, _ to: Int) -> Void)?

    private enum Hit: Equatable { case none, tab(Int), close(Int), plus }
    private var tabFrames: [CGRect] = []
    private var plusFrame = CGRect.zero
    private var hover = Hit.none { didSet { if hover != oldValue { needsDisplay = true } } }
    private var pressedClose: Int?
    /// The press on free space, kept until the mouse moves; macOS starts a window move from the press, not from a later drag event.
    private var windowMovePress: NSEvent?
    /// The tab being dragged and where its left edge currently is.
    private var dragging: (index: Int, minX: CGFloat)?
    private var tracking: NSTrackingArea?
    /// One glow per tab, lit while its repository fetches.
    private var glows: [TabFetchGlow] = []

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    /// Marks the whole row as a control for the title bar, so macOS does not start a window move under a tab.
    override var isOpaque: Bool { true }
    /// Without this the first click into an inactive window only activates it, and a drag from there moves the window instead of the tab.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Layout

    override func layout() {
        super.layout()
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.bodyStrong]
        var widths = items.map { item -> CGFloat in
            let natural = ceil((item.title as NSString).size(withAttributes: attributes).width) + M.titleInset + M.closeSlot + (item.hasFailed ? M.failedSlot : 0)
            return min(max(natural, M.width.lowerBound), M.width.upperBound)
        }
        let available = bounds.width - leadingInset - M.newTabSlot - Theme.Space.m
        let total = widths.reduce(0, +)
        if total > available, total > 0 {
            let scale = available / total
            widths = widths.map { max(floor($0 * scale), M.compressedWidth) }
        }
        var x = leadingInset
        tabFrames = widths.map { width in
            defer { x += width }
            return CGRect(x: x, y: bounds.height - M.height, width: width, height: M.height)
        }
        plusFrame = CGRect(x: x + M.newTabGap, y: Self.height - (M.height + M.newTabButton.height) / 2, width: M.newTabButton.width, height: M.newTabButton.height)
        layoutGlows()
        // AppKit does not retain a tool tip's owner, so the view itself answers for every rectangle.
        removeAllToolTips()
        for frame in tabFrames + [plusFrame] { addToolTip(frame, owner: self, userData: nil) }
    }

    private func layoutGlows() {
        while glows.count < tabFrames.count {
            let glow = TabFetchGlow()
            addSubview(glow)
            glows.append(glow)
        }
        for (index, glow) in glows.enumerated() {
            let fetching = items.indices.contains(index) && items[index].isFetching && tabFrames.indices.contains(index)
            if fetching {
                // Wide enough for the active tab's flares.
                let frame = tabFrames[index].insetBy(dx: -M.radius, dy: 0)
                glow.frame = frame
                glow.sourceY = M.Glow.drop
                var shift = CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
                let outline = index == activeIndex ? activeTabOutline(tabFrames[index]) : inactiveTabOutline(tabFrames[index])
                glow.outline = outline.cgPath.copy(using: &shift)
            }
            glow.isActive = fetching
        }
        updateGlowProgress()
    }

    private func updateGlowProgress() {
        for (index, glow) in glows.enumerated() where items.indices.contains(index) {
            glow.progress = items[index].fetchProgress
        }
    }

    /// The plus opens a new tab, named and with its shortcut as the menu has them.
    private static var plusToolTip: String {
        let title = CommandSpec.newTab.title.text
        guard let shortcut = CommandSpec.newTab.shortcut?.display else { return title }
        return String(localized: "window.tabs.plusToolTip", defaultValue: "\(title) (\(shortcut))", bundle: .module, comment: "Tooltip of the tab row's plus button: the command's title and its shortcut.")
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        switch hit(at: point) {
        case .plus: Self.plusToolTip
        case .tab(let index), .close(let index): items.indices.contains(index) ? items[index].toolTip ?? "" : ""
        case .none: ""
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    private func closeFrame(in tab: CGRect) -> CGRect {
        CGRect(x: tab.maxX - Theme.Space.s - M.closeButton, y: tab.midY - M.closeButton / 2, width: M.closeButton, height: M.closeButton)
    }

    private func hit(at point: CGPoint) -> Hit {
        if plusFrame.contains(point) { return .plus }
        guard let index = tabFrames.firstIndex(where: { $0.contains(point) }) else { return .none }
        return closeFrame(in: tabFrames[index]).contains(point) ? .close(index) : .tab(index)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        Theme.Tabs.strip.setFill()
        bounds.fill()

        // The dragged tab follows the mouse and is drawn last, on top of its neighbours.
        let order = tabFrames.indices.filter { $0 != dragging?.index } + (dragging.map { [$0.index] } ?? [])
        for index in order {
            var frame = tabFrames[index]
            if let dragging, dragging.index == index { frame.origin.x = dragging.minX }
            let isActive = index == activeIndex
            let isHovered = hover == .tab(index) || hover == .close(index)
            if isActive {
                Theme.surface1.setFill()
                activeTabPath(frame).fill()
            } else {
                if isHovered {
                    Theme.ink.withAlphaComponent(Theme.Wash.hover).setFill()
                    NSBezierPath(roundedRect: frame.insetBy(dx: M.hoverInset.width, dy: M.hoverInset.height), xRadius: M.hoverRadius, yRadius: M.hoverRadius).fill()
                }
                let leftNeighbourIsQuiet = index > 0 && index - 1 != activeIndex && hover != .tab(index - 1) && hover != .close(index - 1)
                if leftNeighbourIsQuiet, !isHovered {
                    Theme.hairline.setFill()
                    CGRect(x: frame.minX, y: frame.minY + M.separatorInset, width: Theme.Stroke.hairline, height: frame.height - 2 * M.separatorInset).fill()
                }
            }

            let showsClose = isHovered
            let titleX = frame.minX + M.titleInset + (items[index].hasFailed ? M.failedSlot : 0)
            let textWidth = frame.maxX - titleX - (showsClose ? M.closeSlot : Theme.Cell.leading)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [.font: isActive ? Theme.bodyStrong : Theme.body, .foregroundColor: isActive ? Theme.ink : Theme.inkMuted, .paragraphStyle: paragraph]
            let title = NSAttributedString(string: items[index].title, attributes: attributes)
            let textHeight = title.size().height
            title.draw(in: CGRect(x: titleX, y: frame.midY - textHeight / 2, width: max(textWidth, 0), height: textHeight))

            if items[index].hasFailed {
                NSImage.warning.draw(in: CGRect(x: frame.minX + M.titleInset, y: frame.midY - Theme.Icon.small / 2, width: Theme.Icon.small, height: Theme.Icon.small), tint: Theme.clay, context: context)
            }
            if showsClose {
                let box = closeFrame(in: frame)
                if hover == .close(index) {
                    Theme.ink.withAlphaComponent(Theme.Wash.pressed).setFill()
                    NSBezierPath(roundedRect: box, xRadius: M.closeRadius, yRadius: M.closeRadius).fill()
                }
                NSImage.xmark.draw(in: box.insetBy(dx: M.closeGlyphInset, dy: M.closeGlyphInset), tint: Theme.inkMuted, context: context)
            }
        }

        if hover == .plus {
            Theme.ink.withAlphaComponent(Theme.Wash.hoverStrong).setFill()
            NSBezierPath(roundedRect: plusFrame, xRadius: Theme.Radius.sm, yRadius: Theme.Radius.sm).fill()
        }
        NSImage.plus.draw(in: CGRect(x: plusFrame.midX - Theme.Icon.small / 2, y: plusFrame.midY - Theme.Icon.small / 2, width: Theme.Icon.small, height: Theme.Icon.small), tint: Theme.inkMuted, context: context)
    }

    /// The active tab's outline without its bottom edge, where it opens into the toolbar.
    private func activeTabOutline(_ frame: CGRect) -> NSBezierPath {
        let path = activeTabPath(frame)
        let open = NSBezierPath()
        var points = [CGPoint](repeating: .zero, count: 3)
        for index in 0..<path.elementCount {
            switch path.element(at: index, associatedPoints: &points) {
            case .moveTo: open.move(to: points[0])
            case .lineTo: open.line(to: points[0])
            case .curveTo, .cubicCurveTo: open.curve(to: points[2], controlPoint1: points[0], controlPoint2: points[1])
            default: break
            }
        }
        return open
    }

    /// A background tab that fetches glows inside a rounded rectangle, as its hover does.
    private func inactiveTabOutline(_ frame: CGRect) -> NSBezierPath {
        NSBezierPath(roundedRect: frame.insetBy(dx: M.hoverInset.width, dy: M.hoverInset.height), xRadius: M.hoverRadius, yRadius: M.hoverRadius)
    }

    /// Rounded at the top, and at the bottom the outline swings outward so the tab runs into the toolbar below.
    private func activeTabPath(_ frame: CGRect) -> NSBezierPath {
        let r = M.radius
        let k = Self.cornerHandle
        let path = NSBezierPath()
        path.move(to: CGPoint(x: frame.minX - r, y: frame.maxY))
        path.curve(to: CGPoint(x: frame.minX, y: frame.maxY - r), controlPoint1: CGPoint(x: frame.minX - r * k, y: frame.maxY), controlPoint2: CGPoint(x: frame.minX, y: frame.maxY - r * k))
        path.line(to: CGPoint(x: frame.minX, y: frame.minY + r))
        path.curve(to: CGPoint(x: frame.minX + r, y: frame.minY), controlPoint1: CGPoint(x: frame.minX, y: frame.minY + r * k), controlPoint2: CGPoint(x: frame.minX + r * k, y: frame.minY))
        path.line(to: CGPoint(x: frame.maxX - r, y: frame.minY))
        path.curve(to: CGPoint(x: frame.maxX, y: frame.minY + r), controlPoint1: CGPoint(x: frame.maxX - r * k, y: frame.minY), controlPoint2: CGPoint(x: frame.maxX, y: frame.minY + r * k))
        path.line(to: CGPoint(x: frame.maxX, y: frame.maxY - r))
        path.curve(to: CGPoint(x: frame.maxX + r, y: frame.maxY), controlPoint1: CGPoint(x: frame.maxX, y: frame.maxY - r * k), controlPoint2: CGPoint(x: frame.maxX + r * k, y: frame.maxY))
        path.close()
        return path
    }

    // MARK: Mouse

    /// Follows the mouse until the button comes up. Past a few points of movement the tab comes loose and follows the mouse, swapping places with the neighbours it passes.
    private func trackTabDrag(from start: Int, event: NSEvent) {
        let startX = convert(event.locationInWindow, from: nil).x
        guard tabFrames.indices.contains(start), tabFrames.count > 1 else { return }
        let grab = startX - tabFrames[start].minX
        var index = start
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            let x = convert(next.locationInWindow, from: nil).x
            guard dragging != nil || abs(x - startX) > Theme.dragThreshold else { continue }
            let width = tabFrames[index].width
            let lowest = tabFrames.first!.minX
            let highest = tabFrames.last!.maxX - width
            let minX = min(max(x - grab, lowest), highest)
            // A tab swaps once its leading edge in the direction of travel passes the neighbour's middle, so wide and narrow tabs both reach every place.
            if index + 1 < tabFrames.count, minX + width > tabFrames[index + 1].midX {
                onMove?(index, index + 1)
                index += 1
                layoutSubtreeIfNeeded()
            } else if index > 0, minX < tabFrames[index - 1].midX {
                onMove?(index, index - 1)
                index -= 1
                layoutSubtreeIfNeeded()
            }
            dragging = (index, minX)
            needsDisplay = true
        }
        dragging = nil
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        hover = hit(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        hover = .none
    }

    override func mouseDown(with event: NSEvent) {
        switch hit(at: convert(event.locationInWindow, from: nil)) {
        case .tab(let index):
            onSelect?(index)
            trackTabDrag(from: index, event: event)
        case .close(let index):
            pressedClose = index
        case .plus:
            onNew?()
        case .none:
            // The empty part of the row is the window's title bar.
            if event.clickCount == 2 { window?.performZoom(nil) } else { windowMovePress = event }
        }
    }

    /// The window move starts with the first real movement; starting it on a plain click makes AppKit log a warning.
    override func mouseDragged(with event: NSEvent) {
        guard let press = windowMovePress else { return }
        windowMovePress = nil
        window?.performDrag(with: press)
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressedClose = nil }
        windowMovePress = nil
        guard let pressedClose, hit(at: convert(event.locationInWindow, from: nil)) == .close(pressedClose) else { return }
        hover = .none
        onClose?(pressedClose)
    }

    override func otherMouseUp(with event: NSEvent) {
        switch hit(at: convert(event.locationInWindow, from: nil)) {
        case .tab(let index), .close(let index): onClose?(index)
        default: break
        }
    }
}

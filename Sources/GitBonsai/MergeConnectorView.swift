import GitBonsaiCore
import AppKit
import GitEngine

extension NSBezierPath {
    /// A curved band that connects a range of lines in one column with its counterpart in the next, each given by the column's edge and the range's top and bottom.
    static func band(from start: (x: CGFloat, top: CGFloat, bottom: CGFloat), to end: (x: CGFloat, top: CGFloat, bottom: CGFloat)) -> NSBezierPath {
        let path = NSBezierPath()
        let middle = (start.x + end.x) / 2
        path.move(to: NSPoint(x: start.x, y: start.top))
        path.curve(to: NSPoint(x: end.x, y: end.top), controlPoint1: NSPoint(x: middle, y: start.top), controlPoint2: NSPoint(x: middle, y: end.top))
        path.line(to: NSPoint(x: end.x, y: end.bottom))
        path.curve(to: NSPoint(x: start.x, y: start.bottom), controlPoint1: NSPoint(x: middle, y: end.bottom), controlPoint2: NSPoint(x: middle, y: start.bottom))
        path.close()
        return path
    }
}

/// The strip between one side and the result: a band for each change from the lines it covers in the side to the lines it covers in the result, and beside the side the button that takes it, adds it below the other side or takes it out again.
/// The bands follow both columns as they scroll; the buttons are real buttons, placed again whenever the columns move.
final class MergeConnectorView: NSView {
    typealias M = Theme.Conflict
    let side: ConflictSide
    /// A button was clicked: the change and what it does.
    var onAction: ((Int, MergeColumnsModel.Action) -> Void)?
    /// The y of a line's top edge in a column, in this view's coordinates.
    var sideY: ((Int) -> CGFloat)?
    var resultY: ((Int) -> CGFloat)?
    /// The stripes' offset in this view's coordinates that continues the result column's hatch.
    var hatchPhase: (() -> CGFloat)?
    private var changes: [MergeColumnsModel.Change] = []
    var current: Int? { didSet { needsDisplay = true } }
    private var buttons: [MergeActionButton] = []

    init(side: ConflictSide) {
        self.side = side
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    func show(_ changes: [MergeColumnsModel.Change], sides: ConflictSides) {
        self.changes = changes
        let wanted = changes.compactMap { change in action(of: change).map { (change, $0) } }
        while buttons.count < wanted.count {
            let button = MergeActionButton(side: side)
            button.target = self
            button.action = #selector(clicked(_:))
            addSubview(button)
            buttons.append(button)
        }
        for (button, (change, action)) in zip(buttons, wanted) {
            button.configure(change: change.index, action: action, name: side == .ours ? sides.ours : sides.theirs)
            button.isHidden = false
        }
        buttons.dropFirst(wanted.count).forEach { $0.isHidden = true }
        reposition()
    }

    private func action(of change: MergeColumnsModel.Change) -> MergeColumnsModel.Action? {
        side == .ours ? change.oursAction : change.theirsAction
    }

    private func range(of change: MergeColumnsModel.Change) -> Range<Int> {
        side == .ours ? change.ours : change.theirs
    }

    private func tint(of change: MergeColumnsModel.Change) -> MergeColumnsModel.Tint? {
        side == .ours ? change.oursTint : change.theirsTint
    }

    /// Puts each button at the top of its change's lines in the side, kept inside the strip.
    func reposition() {
        guard let sideY else { return }
        let size = M.actionSize
        let x = side == .ours ? M.actionInset : bounds.width - M.actionInset - size
        var byChange: [Int: MergeColumnsModel.Change] = [:]
        changes.forEach { byChange[$0.index] = $0 }
        for button in buttons where !button.isHidden {
            guard let change = byChange[button.change] else { continue }
            let range = range(of: change)
            let top = sideY(range.lowerBound)
            let height = sideY(range.upperBound) - top
            let y = top + max(0, (min(height, Theme.TextViewer.lineHeight) - size) / 2)
            button.frame = NSRect(x: x, y: y, width: size, height: size)
        }
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        reposition()
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.surface1.setFill()
        bounds.fill()
        guard let sideY, let resultY else { return }
        // The side's edge is where its column ends, the result's where it begins.
        let sideX: CGFloat = side == .ours ? 0 : bounds.width
        let resultX: CGFloat = side == .ours ? bounds.width : 0
        let phase = hatchPhase?() ?? 0
        for change in changes {
            guard let tint = tint(of: change) else { continue }
            let color = MergeColumnsView.color(of: tint)
            let sideRange = range(of: change)
            let top = (side: sideY(sideRange.lowerBound), result: resultY(change.result.lowerBound))
            let bottom = (side: sideY(sideRange.upperBound), result: resultY(change.result.upperBound))
            guard max(bottom.side, bottom.result) >= dirtyRect.minY, min(top.side, top.result) <= dirtyRect.maxY else { continue }
            let path = NSBezierPath.band(from: (sideX, top.side, bottom.side), to: (resultX, top.result, bottom.result))
            let isTaken = side == .ours ? change.oursTaken : change.theirsTaken
            color.withAlphaComponent(isTaken ? M.takenTint : M.connectorTint).setFill()
            path.fill()
            if tint == .conflict {
                // Anchored like the result's stripes, so the hatch runs on from the band into the column.
                Hatch.fill(path, colour: color.withAlphaComponent(M.hatchTint), phase: phase)
            }
            color.withAlphaComponent(M.connectorEdge).setStroke()
            path.lineWidth = change.index == current ? M.currentEdge : Theme.Stroke.hairline
            path.stroke()
        }
    }

    @objc private func clicked(_ sender: MergeActionButton) {
        guard let action = sender.kind else { return }
        onAction?(sender.change, action)
    }
}

/// A big square button beside one side of a change: `>>` / `<<` takes it, ↘ / ↙ adds it below the other side, ← / → takes it back out.
private final class MergeActionButton: NSButton {
    typealias M = Theme.Conflict
    let side: ConflictSide
    private(set) var change = 0
    private(set) var kind: MergeColumnsModel.Action?
    private var isHovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    init(side: ConflictSide) {
        self.side = side
        super.init(frame: .zero)
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        setButtonType(.momentaryChange)
    }

    required init?(coder: NSCoder) { nil }

    func configure(change: Int, action: MergeColumnsModel.Action, name: String) {
        self.change = change
        kind = action
        let symbol: String
        let tip: String
        switch (action, side) {
        case (.take, _):
            symbol = side == .ours ? "chevron.right.2" : "chevron.left.2"
            tip = RefString(LocalizedStringResource("conflict.action.take", defaultValue: "Take this change of \(name) into the result", bundle: .module, comment: "Tooltip of >> or << beside a change of one side; the argument is the branch")).plain
        case (.addBelow, _):
            symbol = side == .ours ? "arrow.down.right" : "arrow.down.left"
            tip = RefString(LocalizedStringResource("conflict.action.addBelow", defaultValue: "Add this change of \(name) below the other side", bundle: .module, comment: "Tooltip of ↘ or ↙ beside a conflict whose other side is taken already; the argument is the branch")).plain
        case (.untake, _):
            // Back out of the result, towards the side it came from.
            symbol = side == .ours ? "arrow.left" : "arrow.right"
            tip = RefString(LocalizedStringResource("conflict.action.untake", defaultValue: "Take this change of \(name) out of the result", bundle: .module, comment: "Tooltip of the undo button beside a change that is in the result; the argument is the branch")).plain
        }
        let configuration = NSImage.SymbolConfiguration(pointSize: M.actionSymbol, weight: .semibold)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(configuration)
        contentTintColor = MergeColumnsView.color(of: side == .ours ? .ours : .theirs)
        toolTip = tip
        setAccessibilityLabel(tip)
        setAccessibilityIdentifier("conflict.action.\(side == .ours ? "ours" : "theirs").\(change)")
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let tint = MergeColumnsView.color(of: side == .ours ? .ours : .theirs)
        let path = NSBezierPath(roundedRect: bounds, xRadius: M.actionRadius, yRadius: M.actionRadius)
        tint.mixed(into: Theme.surface0, fraction: isHovered || isHighlighted ? M.actionHover : M.actionRest).setFill()
        path.fill()
        super.draw(dirtyRect)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }
}

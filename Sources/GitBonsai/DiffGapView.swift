import AppKit

/// A row over unchanged lines the diff leaves out before, between or after hunks: a chevron under the line numbers and how many lines are hidden. The whole row takes the click and underlines its text under the pointer, like a link.
@MainActor
final class DiffGapView: NSView {
    var onExpand: (() -> Void)?
    /// Room a glass panel covers at the leading side; the chevron and the count keep beside it.
    var leadingInset: CGFloat = 0 { didSet { needsLayout = true } }
    private let chevron = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var area: NSTrackingArea?
    private var isHovered = false { didSet { if isHovered != oldValue { style() } } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: Theme.Icon.small, weight: .regular)
        addSubview(chevron)
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { nil }

    /// Up shows lines above the hunk the row starts, down lines below the hunk it ends. A nil count is not known until the whole file is read.
    func show(hidden: Int?, direction: DiffGaps.Direction) {
        let tip = switch direction {
        case .up: String(localized: "diff.gap.expandUp.toolTip", defaultValue: "Show more lines above the hunk below", bundle: .module)
        case .down: String(localized: "diff.gap.expandDown.toolTip", defaultValue: "Show more lines below the hunk above", bundle: .module)
        }
        chevron.image = NSImage(systemSymbolName: direction == .up ? "chevron.up" : "chevron.down", accessibilityDescription: nil)
        label.stringValue = hidden.map { String(localized: "diff.gap.hiddenLines", defaultValue: "\($0) unmodified lines", bundle: .module, comment: "A row in the diff over unchanged lines it leaves out") } ?? ""
        toolTip = label.stringValue.isEmpty ? tip : "\(tip) (\(label.stringValue))"
        setAccessibilityLabel(toolTip)
        setAccessibilityIdentifier(direction == .up ? "diff.gap.expandUp" : "diff.gap.expandDown")
        style()
        needsLayout = true
    }

    private func style() {
        let colour = isHovered ? Theme.ink : Theme.inkMuted
        chevron.contentTintColor = colour
        label.attributedStringValue = NSAttributedString(string: label.stringValue, attributes: [
            .font: Theme.caption,
            .foregroundColor: colour,
            .underlineStyle: isHovered ? NSUnderlineStyle.single.rawValue : 0,
        ])
    }

    override func layout() {
        super.layout()
        chevron.frame = CGRect(x: leadingInset, y: 0, width: DiffHunkStack.gutterWidth, height: bounds.height)
        label.sizeToFit()
        label.frame.origin = NSPoint(x: leadingInset + DiffNoticeView.textX, y: (bounds.height - label.frame.height) / 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        // Without clipping the dirty rect can reach past the row and over its neighbours.
        Theme.surface1.setFill()
        bounds.fill()
    }

    // MARK: - Click and pointer

    /// The chevron and the label take no clicks of their own; the row does.
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onExpand?() }
    }

    override func accessibilityPerformPress() -> Bool {
        onExpand?()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(tracking)
        area = tracking
    }

    override func cursorUpdate(with event: NSEvent) { LinkCursor.set(overLink: true) }

    override func mouseEntered(with event: NSEvent) { isHovered = true }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        LinkCursor.set(overLink: false)
    }
}

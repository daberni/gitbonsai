import GitBonsaiCore
import AppKit

/// A commit's message in the detail panel, subject and body as one selectable text: as tall as it is up to a maximum, and scrolling inside beyond it as one block, so a long message neither pushes the files down nor gets a scroller of its own beside the subject.
final class CommitMessageView: NSScrollView {
    private let text = NSTextView()
    private var height: NSLayoutConstraint!
    /// A click asks to edit the message.
    var onClick: (() -> Void)? {
        didSet { clicks.action = onClick }
    }
    private lazy var clicks = ClickMonitor(view: self)

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        clicks.update()
    }

    /// `subject` nil shows only `body`.
    /// Space between the view's edge and the text on every side; the scroller sits in it, inside the hover outline.
    private let padding: NSEdgeInsets

    init(subject: String?, body: String, isSelectable: Bool = true, padding: NSEdgeInsets = NSEdgeInsetsZero) {
        self.padding = padding
        super.init(frame: .zero)
        let string = NSMutableAttributedString()
        if let subject {
            let spacing = NSMutableParagraphStyle()
            spacing.paragraphSpacing = body.isEmpty ? 0 : Theme.Detail.spacing
            string.append(NSAttributedString(string: subject, attributes: [.font: Theme.title, .foregroundColor: Theme.ink, .paragraphStyle: spacing]))
            if !body.isEmpty { string.append(NSAttributedString(string: "\n", attributes: [.font: Theme.title, .paragraphStyle: spacing])) }
        }
        string.append(NSAttributedString(string: body, attributes: [.font: Theme.body, .foregroundColor: Theme.inkMuted]))
        // A message can be hundreds of kilobytes; only what is shown or scrolled to gets laid out.
        text.layoutManager?.allowsNonContiguousLayout = true
        text.textStorage?.setAttributedString(string)
        text.isEditable = false
        text.isSelectable = isSelectable
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: padding.left, height: padding.top)
        text.textContainer?.lineFragmentPadding = 0
        // The wrap width leaves the right padding free, which can be wider than the left one: the scroller sits there.
        text.textContainer?.widthTracksTextView = false
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        documentView = text
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        translatesAutoresizingMaskIntoConstraints = false
        height = heightAnchor.constraint(equalToConstant: 0)
        height.isActive = true
    }

    required init?(coder: NSCoder) { nil }

    /// The text wraps at the panel's width, so its height is known only once the width is. The height is decided from the view's own width alone: measuring at the current content width would let a legacy scroller that appears or hides change the wrap, then the height, then the scroller again, a layout loop AppKit ends with an exception.
    override func layout() {
        super.layout()
        let fullWidth = bounds.width
        let fullHeight = measuredHeight(width: fullWidth, scroller: 0)
        let fitting = min(fullHeight, Theme.Detail.messageMaximumHeight + padding.top + padding.bottom)
        text.frame.size.width = fullWidth
        if fullHeight > fitting, scrollerStyle == .legacy {
            _ = measuredHeight(width: fullWidth, scroller: NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
        }
        if height.constant != fitting { height.constant = fitting }
    }

    /// The text wraps clear of the right padding, or of a legacy scroller where that is wider. Layout stops just past the maximum height: beyond it the view scrolls, so the rest of the height does not matter.
    private func measuredHeight(width: CGFloat, scroller: CGFloat) -> CGFloat {
        guard let manager = text.layoutManager, let container = text.textContainer else { return 0 }
        container.size = NSSize(width: max(0, width - padding.left - max(padding.right, scroller)), height: .greatestFiniteMagnitude)
        manager.ensureLayout(forBoundingRect: NSRect(x: 0, y: 0, width: container.size.width, height: Theme.Detail.messageMaximumHeight + 1), in: container)
        return ceil(manager.usedRect(for: container).height + padding.top + padding.bottom)
    }
}

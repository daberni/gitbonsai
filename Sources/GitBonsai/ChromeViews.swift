import GitBonsaiCore
import AppKit

/// A view filled with one theme color; follows light and dark on its own.
final class FillView: NSView {
    private let color: NSColor

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        bounds.fill()
    }
}

extension NSAttributedString {
    /// The small upper-case caption above columns, lists and sections.
    @MainActor static func caption(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text.uppercased(with: AppLanguage.locale), attributes: [.font: Theme.label, .foregroundColor: Theme.inkMuted, .kern: Theme.labelKern])
    }
}

/// The ✕ at the end of a diff's or conflict's bar, which Esc presses too.
final class CloseButton: NSButton {
    init() {
        super.init(frame: .zero)
        let symbol = NSImage.SymbolConfiguration(pointSize: Theme.Icon.small, weight: .medium)
        image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "diff.toolbar.close", defaultValue: "Close", bundle: .module))?.withSymbolConfiguration(symbol)
        bezelStyle = .rounded
        toolTip = String(localized: "diff.toolbar.closeToolTip", defaultValue: "Close (Esc)", bundle: .module)
        keyEquivalent = "\u{1b}"
    }

    required init?(coder: NSCoder) { nil }
}

/// A flat bar in the chrome color with one hairline edge.
class BarView: NSView {
    enum Edge { case top, bottom }
    private let edge: Edge

    init(edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.surface1.setFill()
        bounds.fill()
        Theme.hairline.setFill()
        let line = Theme.Stroke.hairline
        NSRect(x: 0, y: edge == .bottom ? bounds.height - line : 0, width: bounds.width, height: line).fill()
    }
}

/// Shows one of several views at a time, filling itself.
class ContainerView: NSView {
    private(set) var current: NSView?

    func show(_ content: NSView) {
        guard content !== current else { return }
        current?.removeFromSuperview()
        content.translatesAutoresizingMaskIntoConstraints = true
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        current = content
    }
}

/// Content filling a column, with an optional bar pinned to its bottom edge.
final class ColumnWithBottomBar: NSView {
    var showsBar = false { didSet { update() } }
    private let content: NSView
    private let bar: NSView
    private lazy var contentToBottom = content.bottomAnchor.constraint(equalTo: bottomAnchor)
    private lazy var contentToBar = content.bottomAnchor.constraint(equalTo: bar.topAnchor)

    init(content: NSView, bar: NSView) {
        self.content = content
        self.bar = bar
        super.init(frame: .zero)
        // The bar keeps its natural height; the content takes the rest.
        bar.setContentHuggingPriority(.defaultHigh, for: .vertical)

        addConstrainedSubviews([content, bar])
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        update()
    }

    required init?(coder: NSCoder) { nil }

    private func update() {
        bar.isHidden = !showsBar
        contentToBottom.isActive = !showsBar
        contentToBar.isActive = showsBar
    }
}

/// A Liquid Glass panel attached to the window's side edge, rounded only where it meets the history, as a drawer pulled out from the edge.
final class GlassPanelView: NSView {
    enum Side { case leading, trailing }
    private let glass = NSGlassEffectView()
    private let content: NSView
    private let side: Side

    init(content: NSView, side: Side) {
        self.content = content
        self.side = side
        super.init(frame: .zero)
        // The corners on the window's edge reach past it, where the window cuts them off; clipping the panel itself would also cut the glass's rim and shadow at its top and bottom.
        clipsToBounds = false
        glass.cornerRadius = Theme.Radius.lg
        // Regular glass in light and dark, tinted in dark: the history rows underneath would otherwise show through and compete with the panel's content.
        glass.style = .regular

        // The content lives inside the glass, which draws it above its material.
        let holder = NSView()
        holder.addSubview(content)
        glass.contentView = holder
        addSubview(glass)
    }

    required init?(coder: NSCoder) { nil }

    /// A click that nothing in the panel handles ends here: passed on up, the split view would hand it to the history underneath and select a commit there.
    override func mouseDown(with event: NSEvent) {}

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTint()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTint()
    }

    private func updateTint() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard isDark else { return glass.tintColor = nil }
        // The glass takes a fixed colour: a dynamic one resolves against whatever appearance is current when this runs, which during an appearance switch can still be the old one.
        var tint = Theme.surface1
        effectiveAppearance.performAsCurrentDrawingAppearance {
            tint = NSColor(cgColor: Theme.surface1.withAlphaComponent(Theme.Window.panelTintDark).cgColor) ?? tint
        }
        glass.tintColor = tint
    }

    override func layout() {
        super.layout()
        let panel = NSRect(x: 0, y: Theme.Space.s, width: bounds.width, height: bounds.height - Theme.Space.xs - Theme.Space.s)
        let overhang = Theme.Radius.lg
        glass.frame = NSRect(x: side == .leading ? -overhang : 0, y: panel.minY, width: panel.width + overhang, height: panel.height)
        // The content keeps clear of the rounded corners and of the overhang beyond the window's edge.
        content.frame = NSRect(x: side == .leading ? overhang : 0, y: Theme.Space.xs, width: panel.width, height: panel.height - 2 * Theme.Space.xs)
    }
}

/// The history column's content area, which shows the history, a diff or the conflict view; the command bar opens below its top when no history header is visible.
final class HistoryPaneView: ContainerView {
    /// Views that run underneath the glass panels, each told how much of it they cover so its content keeps beside them; other content keeps to the room between the panels.
    var spanning: [(view: NSView, apply: ((leading: CGFloat, trailing: CGFloat)) -> Void)] = []
    var sideInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0) {
        didSet {
            spanning.forEach { $0.apply(sideInsets) }
            needsLayout = true
        }
    }
    /// The one view that also runs underneath the status bar; other content ends above it.
    weak var runsUnderStatusBar: NSView?
    var bottomInset: CGFloat = 0 { didSet { needsLayout = true } }

    override func show(_ content: NSView) {
        super.show(content)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let current else { return }
        let spans = spanning.contains { $0.view === current }
        let bottom = current === runsUnderStatusBar ? 0 : bottomInset
        let x = spans ? 0 : sideInsets.leading
        let width = spans ? bounds.width : max(bounds.width - sideInsets.leading - sideInsets.trailing, 0)
        current.frame = NSRect(x: x, y: bottom, width: width, height: max(bounds.height - bottom, 0))
    }
}

/// The history column: the banner of a running operation above the pane with the history, a diff or the conflict view.
final class HistoryColumnView: NSView {
    /// How much of the column the glass panels cover. The banner has nothing to scroll under them, so it keeps between them, background included; its slot spans the column.
    var sideInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0) {
        didSet {
            pane.sideInsets = sideInsets
            bannerLeading.constant = sideInsets.leading
            bannerTrailing.constant = -sideInsets.trailing
        }
    }
    /// A hidden banner takes no height, and no width either: its sides let go of the column, so its buttons cannot widen the window.
    var showsBanner: Bool {
        didSet { updateBanner() }
    }

    private let pane: HistoryPaneView
    private let banner: NSView
    private let bannerSlot = NSView()
    private lazy var bannerLeading = banner.leadingAnchor.constraint(equalTo: bannerSlot.leadingAnchor)
    private lazy var bannerTrailing = banner.trailingAnchor.constraint(equalTo: bannerSlot.trailingAnchor)

    init(banner: NSView, pane: HistoryPaneView) {
        self.banner = banner
        self.pane = pane
        showsBanner = !banner.isHidden
        super.init(frame: .zero)

        let stack = NSStackView(views: [bannerSlot, pane])
        stack.orientation = .vertical
        stack.spacing = 0
        pane.setContentHuggingPriority(.defaultLow, for: .vertical)
        bannerSlot.addSubview(banner)
        addSubview(stack)
        for view in [banner, stack] { view.translatesAutoresizingMaskIntoConstraints = false }
        stack.pinEdges(to: self)
        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: bannerSlot.topAnchor),
            banner.bottomAnchor.constraint(equalTo: bannerSlot.bottomAnchor),
            bannerSlot.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            bannerSlot.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            pane.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            pane.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
        ])

        updateBanner()
    }

    required init?(coder: NSCoder) { nil }

    private func updateBanner() {
        bannerSlot.isHidden = !showsBanner
        bannerLeading.isActive = showsBanner
        bannerTrailing.isActive = showsBanner
    }
}

import GitBonsaiCore
import AppKit

/// The bar above the diffs of several files: how many, and everything that applies to all of them.
final class StackedDiffBar: BarView {
    enum Action { case stage, unstage, discard }

    var onClose: (() -> Void)?
    var onAction: ((Action) -> Void)?
    private let title = NSTextField(labelWithString: "")
    let toggles = DiffToggles()
    let hunkSteps = HunkSteps()
    private let buttons = NSStackView()
    private let trailing = NSStackView()
    let close = NSButton()
    private var actions: [Action] = []
    private var showsDiffs = false
    private lazy var trailingEdge = trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Space.m)
    /// Room the overview strip below takes at the trailing edge, so the buttons line up with those of the headers.
    var trailingInset: CGFloat = 0 { didSet { trailingEdge.constant = -Theme.Space.m - trailingInset } }

    init() {
        super.init(edge: .bottom)
        title.font = Theme.bodyStrong
        title.textColor = Theme.ink
        let closeSymbol = NSImage.SymbolConfiguration(pointSize: Theme.Icon.small, weight: .medium)
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "diff.toolbar.close", defaultValue: "Close", bundle: .module))?.withSymbolConfiguration(closeSymbol)
        close.bezelStyle = .rounded
        close.toolTip = String(localized: "diff.toolbar.closeToolTip", defaultValue: "Close (Esc)", bundle: .module)
        close.target = self
        close.action = #selector(closePressed(_:))
        close.keyEquivalent = "\u{1b}"
        buttons.orientation = .horizontal
        buttons.spacing = Theme.Space.s
        trailing.orientation = .horizontal
        trailing.spacing = Theme.Space.m

        trailing.setViews([toggles, hunkSteps, buttons, close], in: .leading)
        trailing.setCustomSpacing(Theme.Space.s, after: hunkSteps)
        addConstrainedSubviews([title, trailing])
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Space.m),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            trailingEdge,
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -Theme.Space.m),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        fitToWidth()
        super.layout()
    }

    /// In a narrow window the settings leave first, then the steps, which J and K also do.
    private func fitToWidth() {
        let kept = [title, buttons, close].reduce(0) { $0 + $1.fittingSize.width }
        var room = bounds.width - trailingInset - kept - 4 * Theme.Space.m
        for (view, gap) in [(hunkSteps, Theme.Space.s), (toggles, Theme.Space.m)] as [(NSView, CGFloat)] {
            room -= view.fittingSize.width + gap
            let isHidden = !showsDiffs || room < 0
            if view.isHidden != isHidden { view.isHidden = isHidden }
        }
    }

    /// `showsDiffs` is off for too many files, where only their count shows.
    func show(count: Int, actions: [Action], showsDiffs: Bool, stepsHunks: Bool) {
        self.showsDiffs = showsDiffs
        needsLayout = true
        hunkSteps.isEnabled = stepsHunks
        title.stringValue = String(localized: "diff.stack.count", defaultValue: "\(count) files selected", bundle: .module)
        self.actions = actions
        buttons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, action) in actions.enumerated() {
            let button = NSButton(title: Self.title(of: action), target: self, action: #selector(actionPressed(_:)))
            button.bezelStyle = .rounded
            button.tag = index
            buttons.addArrangedSubview(button)
        }
    }

    private static func title(of action: Action) -> String {
        switch action {
        case .stage: String(localized: "diff.stack.stage", defaultValue: "Stage files", bundle: .module)
        case .unstage: String(localized: "diff.stack.unstage", defaultValue: "Unstage files", bundle: .module)
        case .discard: String(localized: "files.menu.discard", defaultValue: "Discard…", bundle: .module)
        }
    }

    @objc private func actionPressed(_ sender: NSButton) {
        guard actions.indices.contains(sender.tag) else { return }
        onAction?(actions[sender.tag])
    }

    @objc private func closePressed(_ sender: Any?) { onClose?() }
}

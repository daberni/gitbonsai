import AppKit

/// The line above a file list: how many files and lines changed, and on the right the switch between paths and folder tree.
/// The switch shows the layout it switches to; the layout is one setting for every file list, so the switch only asks for a change.
final class FileListSummary: NSView {
    let label = DetailView.makeLabel("", font: Theme.caption, color: Theme.inkMuted, wraps: true)
    var onToggleLayout: (() -> Void)?
    var layout = AppSettings.FileListLayout.flat { didSet { updateSwitch() } }
    private lazy var toggle = LinkButton(target: self, action: #selector(toggleLayout))

    var stringValue: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    var attributedStringValue: NSAttributedString {
        get { label.attributedStringValue }
        set { label.attributedStringValue = newValue }
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        toggle.imagePosition = .imageOnly
        toggle.contentTintColor = Theme.inkMuted
        toggle.setAccessibilityIdentifier("files.layoutToggle")
        for view in [label, toggle] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -Theme.Space.s),
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Space.xs),
            toggle.centerYAnchor.constraint(equalTo: label.centerYAnchor),
        ])
        updateSwitch()
    }

    required init?(coder: NSCoder) { nil }

    private func updateSwitch() {
        let toTree = layout == .flat
        let title = toTree ? String(localized: "files.layout.showTree", defaultValue: "Show as folder tree", bundle: .module, comment: "Tooltip of the switch above a file list to the folder tree") : String(localized: "files.layout.showPaths", defaultValue: "Show as paths", bundle: .module, comment: "Tooltip of the switch above a file list to the flat list of paths")
        toggle.image = (toTree ? Glyph.listTree : Glyph.listFlat).templateImage(size: Theme.Icon.small, accessibilityDescription: title)
        toggle.toolTip = title
    }

    @objc private func toggleLayout() {
        onToggleLayout?()
    }
}

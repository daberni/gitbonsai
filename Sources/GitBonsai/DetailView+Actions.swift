import AppKit
import GitBonsaiCore

/// The row of actions under a commit's details: the two most common entries of its menu as buttons, and the whole menu behind `⋯`.
extension DetailView {
    /// The entries come from the commit menu's contributors, so a button is enabled exactly when its menu entry is.
    struct CommitActions {
        let cherryPick: MenuEntry
        let createBranch: MenuEntry
        /// The commit row's context menu, built when it opens.
        let menu: @MainActor () -> [[MenuEntry]]
    }

    static var cherryPickTitle: LocalizedStringResource {
        LocalizedStringResource("detail.commit.action.cherryPick", defaultValue: "Cherry-Pick", bundle: .module, comment: "Detail panel: button that cherry-picks the shown commit onto the current branch")
    }

    func addActions(_ actions: CommitActions) {
        let cherryPick = actionButton(Self.cherryPickTitle.text, entry: actions.cherryPick, identifier: "detail.commit.cherryPick")
        let createBranch = actionButton(String(localized: "detail.commit.action.createBranch", defaultValue: "Create Branch…", bundle: .module, comment: "Detail panel: button that opens the sheet to create a branch at the shown commit"), entry: actions.createBranch, identifier: "detail.commit.createBranch")
        let more = ActionMenuButton(menu: actions.menu)
        let title = String(localized: "detail.commit.action.more", defaultValue: "More Actions", bundle: .module, comment: "Detail panel: the ⋯ button that opens the commit's context menu")
        more.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: title)
        more.imagePosition = .imageOnly
        more.toolTip = title
        more.setAccessibilityIdentifier("detail.commit.more")
        for button in [cherryPick, createBranch, more] {
            button.bezelStyle = .push
            button.controlSize = Theme.Detail.Actions.controlSize
        }
        let row = NSStackView(views: [cherryPick, createBranch, more])
        row.orientation = .horizontal
        row.spacing = Theme.Detail.Actions.spacing
        add(row, fill: false)
    }

    private func actionButton(_ title: String, entry: MenuEntry, identifier: String) -> NSButton {
        let button = EntryButton(title: title, entry: entry)
        button.setAccessibilityIdentifier(identifier)
        return button
    }
}

/// A button that runs one menu entry; a disabled entry gives its reason as the tooltip, as in the menu.
private final class EntryButton: NSButton {
    private var run: (@MainActor () -> Void)?

    init(title: String, entry: MenuEntry) {
        super.init(frame: .zero)
        self.title = title
        if case .action(let action) = entry.content { run = action }
        isEnabled = entry.isEnabled && run != nil
        toolTip = entry.disabledReason ?? entry.plainTitle
        target = self
        action = #selector(runEntry(_:))
    }

    required init?(coder: NSCoder) { nil }

    @objc private func runEntry(_ sender: Any?) {
        run?()
    }
}

/// `⋯`: opens the commit's menu below itself.
private final class ActionMenuButton: NSButton {
    private let menuGroups: @MainActor () -> [[MenuEntry]]

    init(menu: @escaping @MainActor () -> [[MenuEntry]]) {
        menuGroups = menu
        super.init(frame: .zero)
        title = ""
        target = self
        action = #selector(openMenu(_:))
    }

    required init?(coder: NSCoder) { nil }

    @objc private func openMenu(_ sender: Any?) {
        MenuAdapter.menu(menuGroups()).popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + Theme.Space.xs), in: self)
    }
}

import GitBonsaiCore
import AppKit
import GitEngine
import Foundation

/// The toolbar of a repository tab in three parts: search on the left, the actions centred in the window, the open buttons on the right.
final class RepositoryToolbar: NSView {
    /// Each action button is enabled once its handler is set.
    var onBranch: (() -> Void)? { didSet { branch.isEnabled = onBranch != nil } }
    var onPop: (() -> Void)? { didSet { pop.isEnabled = onPop != nil } }
    /// The variants in the fetch button's menu, the first enabled one its default.
    var fetchMenu: (() -> NSMenu)?
    /// Cancels the running fetch, pull or push; the running button offers it.
    var onCancelRemote: ((RemoteActivity.Kind) -> Void)?
    /// The menus of Pull and Push, the first enabled entry each button's default; the buttons start disabled until the repository state enables them.
    var pullMenu: (() -> NSMenu)?
    var pushMenu: (() -> NSMenu)?
    var stashMenu: (() -> NSMenu)?
    /// Open the tab's worktree in an editor, and in a terminal or Finder; each menu's first entry is its button's default.
    var editorMenu: (() -> NSMenu)?
    var openInMenu: (() -> NSMenu)?
    private lazy var fetchButton = MenuButton(LocalizedStringResource("toolbar.fetch.title", defaultValue: "Fetch", bundle: .module, comment: "Toolbar button."), "arrow.down.to.line", enabled: true) { [weak self] in self?.fetchMenu?() ?? NSMenu() }
    private lazy var pull = MenuButton(LocalizedStringResource("toolbar.pull.title", defaultValue: "Pull", bundle: .module, comment: "Toolbar button."), "arrow.down", enabled: false) { [weak self] in self?.pullMenu?() ?? NSMenu() }
    private lazy var push = MenuButton(LocalizedStringResource("toolbar.push.title", defaultValue: "Push", bundle: .module, comment: "Toolbar button."), "arrow.up", enabled: false) { [weak self] in self?.pushMenu?() ?? NSMenu() }
    private lazy var branch = button(LocalizedStringResource("toolbar.branch.title", defaultValue: "Branch", bundle: .module, comment: "Toolbar button that creates a branch."), "arrow.triangle.branch", #selector(runBranch(_:)))
    private lazy var stash = MenuButton(LocalizedStringResource("toolbar.stash.title", defaultValue: "Stash", bundle: .module, comment: "Toolbar button, the verb."), "tray.and.arrow.down", enabled: false) { [weak self] in self?.stashMenu?() ?? NSMenu() }
    /// The open buttons' titles, long while the toolbar has room for them and short once they would reach the centred actions.
    private let openTitles = (
        editor: String(localized: "toolbar.openEditor.title", defaultValue: "Open Editor", bundle: .module, comment: "Toolbar button that opens the worktree in the default editor; its menu lists the editors."),
        editorShort: String(localized: "toolbar.openEditor.shortTitle", defaultValue: "Editor", bundle: .module, comment: "Open Editor toolbar button when the window is narrow."),
        openIn: String(localized: "toolbar.openIn.title", defaultValue: "Open In…", bundle: .module, comment: "Toolbar button that opens the worktree in the default terminal; its menu lists the terminals and Finder."),
        openInShort: String(localized: "toolbar.openIn.shortTitle", defaultValue: "Open", bundle: .module, comment: "Open In… toolbar button when the window is narrow.")
    )
    private lazy var openEditor = MenuButton(LocalizedStringResource("toolbar.openEditor.title", defaultValue: "Open Editor", bundle: .module, comment: "Toolbar button that opens the worktree in the default editor; its menu lists the editors."), "chevron.left.forwardslash.chevron.right", enabled: true) { [weak self] in self?.editorMenu?() ?? NSMenu() }
    private lazy var openIn = MenuButton(LocalizedStringResource("toolbar.openIn.title", defaultValue: "Open In…", bundle: .module, comment: "Toolbar button that opens the worktree in the default terminal; its menu lists the terminals and Finder."), "arrow.up.forward.app", enabled: true) { [weak self] in self?.openInMenu?() ?? NSMenu() }
    private lazy var pop = button(LocalizedStringResource("toolbar.pop.title", defaultValue: "Pop", bundle: .module, comment: "Toolbar button that pops the latest stash."), "tray.and.arrow.up", #selector(runPop(_:)))

    /// Commits to pull and to push as badges on their buttons; the push badge also warns of a missing upstream.
    private let behindBadge = CornerBadge()
    private let aheadBadge = CornerBadge()
    private let searchField = CommitSearchField()
    private var opening = NSStackView()
    private var actions = NSStackView()
    /// The standard pair at both ends: the sidebar toggle by the window's leading edge, the detail panel's at the trailing one.
    var onToggleSidebar: (() -> Void)?
    var onToggleDetail: (() -> Void)?
    private lazy var sidebarToggle = panelToggle("sidebar.left", #selector(runToggleSidebar(_:)), identifier: "toolbar.toggleSidebar")
    private lazy var detailToggle = panelToggle("sidebar.right", #selector(runToggleDetail(_:)), identifier: "toolbar.toggleDetail")

    init() {
        super.init(frame: .zero)
        actions = NSStackView(views: [
            fetchButton,
            pull,
            push,
            branch,
            stash,
            pop,
        ])
        actions.orientation = .horizontal
        actions.spacing = Theme.Space.s
        actions.translatesAutoresizingMaskIntoConstraints = false

        searchField.translatesAutoresizingMaskIntoConstraints = false
        opening = NSStackView(views: [openEditor, openIn])
        opening.orientation = .horizontal
        opening.spacing = Theme.Space.s
        opening.translatesAutoresizingMaskIntoConstraints = false
        for (button, kind) in [(fetchButton, RemoteActivity.Kind.fetch), (pull, .pull), (push, .push)] {
            button.runningMenu = { [weak self] in self?.cancelMenu(kind) ?? NSMenu() }
        }

        for toggle in [sidebarToggle, detailToggle] { toggle.translatesAutoresizingMaskIntoConstraints = false }
        for view in [sidebarToggle, actions, searchField, opening, detailToggle, behindBadge, aheadBadge] { addSubview(view) }
        for (badge, button) in [(behindBadge, pull), (aheadBadge, push)] {
            NSLayoutConstraint.activate([
                badge.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: Theme.Badge.overhang),
                badge.topAnchor.constraint(equalTo: button.topAnchor, constant: -Theme.Badge.overhang),
            ])
        }
        NSLayoutConstraint.activate([
            actions.centerXAnchor.constraint(equalTo: centerXAnchor),
            actions.centerYAnchor.constraint(equalTo: centerYAnchor),
            sidebarToggle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Space.m),
            sidebarToggle.centerYAnchor.constraint(equalTo: centerYAnchor),
            detailToggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Space.m),
            detailToggle.centerYAnchor.constraint(equalTo: centerYAnchor),
            searchField.leadingAnchor.constraint(equalTo: sidebarToggle.trailingAnchor, constant: Theme.Space.s),
            searchField.centerYAnchor.constraint(equalTo: centerYAnchor),
            opening.trailingAnchor.constraint(equalTo: detailToggle.leadingAnchor, constant: -Theme.Space.s),
            opening.centerYAnchor.constraint(equalTo: centerYAnchor),
            searchField.widthAnchor.constraint(lessThanOrEqualToConstant: Theme.Window.searchWidth),
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: Theme.Toolbar.searchMinWidth),
            searchField.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -Theme.Space.s),
            preferredSearchWidth,
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    func connectSearch(to history: HistoryViewController) {
        history.connect(searchField: searchField)
    }

    func focusSearch() {
        window?.makeFirstResponder(searchField)
    }

    /// Full width unless the centred actions need the room. Below the priority of a window resize, so a narrower window shrinks the field instead of stopping at its full width.
    private lazy var preferredSearchWidth: NSLayoutConstraint = {
        let constraint = searchField.widthAnchor.constraint(equalToConstant: Theme.Window.searchWidth)
        constraint.priority = NSLayoutConstraint.Priority(NSLayoutConstraint.Priority.windowSizeStayPut.rawValue - 1)
        return constraint
    }()

    /// The open buttons give way to the centred actions: first their short titles, then they leave the toolbar; the menus and shortcuts keep their actions.
    override func layout() {
        let fullWidth = openEditor.width(with: openTitles.editor) + openIn.width(with: openTitles.openIn) + opening.spacing
        let shortWidth = openEditor.width(with: openTitles.editorShort) + openIn.width(with: openTitles.openInShort) + opening.spacing
        let actionsEnd = bounds.midX + actions.fittingSize.width / 2
        let room = bounds.maxX - Theme.Space.m - detailToggle.fittingSize.width - Theme.Space.s - (actionsEnd + Theme.Space.s)
        let compact = fullWidth > room
        let editorTitle = compact ? openTitles.editorShort : openTitles.editor
        if openEditor.title != editorTitle {
            openEditor.title = editorTitle
            openIn.title = compact ? openTitles.openInShort : openTitles.openIn
        }
        opening.isHidden = shortWidth > room
        super.layout()
    }

    // No edge below: the history header and the glass sidebar already mark where the content starts.
    override func draw(_ dirtyRect: NSRect) {
        Theme.surface1.setFill()
        bounds.fill()
    }

    /// Buttons that run directly start disabled and come alive when their handler is set.
    private func button(_ title: LocalizedStringResource, _ symbol: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title.text, target: self, action: action)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.isEnabled = false
        return button
    }

    /// Icon-only toggles as in Finder, Xcode or Pages: borderless until hovered.
    private func panelToggle(_ symbol: String, _ action: Selector, identifier: String) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(), target: self, action: action)
        button.bezelStyle = .toolbar
        button.isBordered = true
        button.showsBorderOnlyWhileMouseInside = true
        button.controlSize = .large
        button.setAccessibilityIdentifier(identifier)
        return button
    }

    /// Names each toggle after what a click on it does now, with its shortcut.
    func showPanels(sidebar: Bool, detail: Bool) {
        let sidebarTitle: LocalizedStringResource
        if sidebar { sidebarTitle = LocalizedStringResource("command.hideSidebar.title", defaultValue: "Hide sidebar", bundle: .module) } else { sidebarTitle = LocalizedStringResource("command.showSidebar.title", defaultValue: "Show sidebar", bundle: .module) }
        let detailTitle: LocalizedStringResource
        if detail { detailTitle = LocalizedStringResource("command.hideDetail.title", defaultValue: "Hide detail panel", bundle: .module) } else { detailTitle = LocalizedStringResource("command.showDetail.title", defaultValue: "Show detail panel", bundle: .module) }
        for (button, title, spec) in [(sidebarToggle, sidebarTitle, CommandSpec.toggleSidebar), (detailToggle, detailTitle, CommandSpec.toggleDetail)] {
            button.setAccessibilityLabel(title.text)
            guard let shortcut = spec.shortcut?.display else {
                button.toolTip = title.text
                continue
            }
            button.toolTip = String(localized: "toolbar.panelToggle.toolTip", defaultValue: "\(title.text) (\(shortcut))", bundle: .module, comment: "Tooltip of the toolbar's sidebar and detail panel toggles: what a click does and its shortcut.")
        }
    }

    @objc private func runToggleSidebar(_ sender: Any?) {
        Log.command.info("toggleSidebar from toolbar")
        onToggleSidebar?()
    }

    @objc private func runToggleDetail(_ sender: Any?) {
        Log.command.info("toggleDetail from toolbar")
        onToggleDetail?()
    }

    @objc private func runBranch(_ sender: Any?) {
        Log.command.info("newBranch from toolbar")
        onBranch?()
    }

    @objc private func runPop(_ sender: Any?) {
        Log.command.info("pop from toolbar")
        onPop?()
    }

    func showStash(blocker: CommandRules.Blocker?) {
        stash.isEnabled = blocker == nil
        stash.toolTip = blocker?.reason.text
    }

    /// The action on a running button cancels that specific operation.
    func showRemoteActions(_ state: CommandRules.State, branch: Branch?, lacksUpstream: Bool, running: Set<RemoteActivity.Kind>) {
        let upstream = branch?.upstream
        behindBadge.show(branch?.behind.map(CornerBadge.Content.count))
        let pullToolTip = upstream.flatMap { up in branch?.behind.map { Self.behind($0, up.trackingBranch.shortName) } }
        let pushToolTip: String?
        if lacksUpstream {
            aheadBadge.show(.symbol("exclamationmark"), tone: .danger)
            pushToolTip = String(localized: "toolbar.push.noUpstreamToolTip", defaultValue: "No upstream: the first push creates the branch on the remote and sets it as upstream.", bundle: .module)
        } else {
            aheadBadge.show(branch?.ahead.map(CornerBadge.Content.count))
            pushToolTip = upstream.flatMap { up in branch?.ahead.map { Self.ahead($0, up.trackingBranch.shortName) } }
        }
        let fetchToolTip = String(localized: "toolbar.fetch.toolTip", defaultValue: "Fetch all remotes; more options behind the arrow", bundle: .module)
        let actions: [(MenuButton, RemoteActivity.Kind, CommandRules.Blocker?, String?)] = [
            (fetchButton, .fetch, CommandRules.fetch(state), fetchToolTip),
            (pull, .pull, CommandRules.pull(state), pullToolTip),
            (push, .push, CommandRules.push(state), pushToolTip),
        ]
        for (button, kind, blocker, toolTip) in actions {
            button.isRunning = running.contains(kind)
            // A blocked push still leaves its variants, such as pushing tags from a detached HEAD.
            let offersOnlyVariants = kind == .push && blocker != nil && CommandRules.pushToRemote(state) == nil
            button.isEnabled = button.isRunning || blocker == nil || offersOnlyVariants
            if button.isRunning {
                button.toolTip = CommandRules.Blocker.remoteRunning(kind).reason.text
            } else {
                button.toolTip = offersOnlyVariants ? nil : blocker?.reason.text ?? toolTip
            }
        }
    }

    private func cancelMenu(_ kind: RemoteActivity.Kind) -> NSMenu {
        let title = switch kind {
        case .fetch: LocalizedStringResource("toolbar.fetch.cancel", defaultValue: "Cancel Fetch", bundle: .module, comment: "Menu item of the running Fetch button.")
        case .pull: LocalizedStringResource("toolbar.pull.cancel", defaultValue: "Cancel Pull", bundle: .module, comment: "Menu item of the running Pull button.")
        case .push: LocalizedStringResource("toolbar.push.cancel", defaultValue: "Cancel Push", bundle: .module, comment: "Menu item of the running Push button.")
        }
        let menu = NSMenu()
        menu.addItem(ActionMenuItem(title) { [weak self] in self?.onCancelRemote?(kind) })
        return menu
    }

    private static func behind(_ count: Int, _ upstream: String) -> String {
        count == 0 ? upToDate(upstream) : String(localized: "toolbar.pull.behind", defaultValue: "\(count) commits behind \(upstream)", bundle: .module)
    }

    private static func ahead(_ count: Int, _ upstream: String) -> String {
        count == 0 ? upToDate(upstream) : String(localized: "toolbar.push.ahead", defaultValue: "\(count) commits ahead of \(upstream)", bundle: .module)
    }

    private static func upToDate(_ upstream: String) -> String {
        String(localized: "toolbar.sync.upToDate", defaultValue: "Up to date with \(upstream)", bundle: .module)
    }
}

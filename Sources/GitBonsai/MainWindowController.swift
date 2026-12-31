import GitBonsaiCore
import System
import AppKit
import GitEngine
import Hosting

/// The one app window: the tab row in the title bar, and below it the content of the active tab.
/// It coordinates the tab list, the repository opener and the title bar row, and answers the window's menu actions.
final class MainWindowController: NSWindowController, NSWindowDelegate {
    let context: AppContext
    var store: SessionStore { context.sessions }
    private let openSettings: (SettingsWindowController.Section?) -> Void
    let commandBar: CommandBarController
    let opener: RepositoryOpener
    private let content = TabContentView()
    private let root: FillView
    let titlebar: TitlebarTabRow
    var tabs = TabList()
    var closedTabs = ClosedTabs()
    private var frameKeeper: WindowFrameKeeper!
    /// One set of panel widths for all tabs of the window.
    let panelWidths: PanelWidths

    private var tabBar: TabBarView { titlebar.tabBar }

    init(context: AppContext, openSettings: @escaping (SettingsWindowController.Section?) -> Void) {
        self.context = context
        self.openSettings = openSettings
        opener = RepositoryOpener(settings: context.settings)
        commandBar = CommandBarController(persistence: context.persistence)
        let store = context.sessions
        panelWidths = store.panelWidths
        let window = TabSwitchingWindow(contentRect: NSRect(origin: .zero, size: Theme.Window.defaultSize), styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        let root = FillView(color: Theme.Tabs.strip)
        self.root = root
        titlebar = TitlebarTabRow(window: window, root: root)
        super.init(window: window)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Theme.Tabs.strip
        window.tabbingMode = .disallowed
        // An empty compact toolbar makes the title bar exactly as tall as the tab row, so macOS itself centres the traffic lights on it.
        window.toolbar = NSToolbar(identifier: "GitBonsaiTitlebar")
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        window.minSize = Theme.Window.minimumSize
        window.delegate = self
        window.onSwitchTab = { [weak self] forward in self?.switchTab(forward: forward) ?? false }
        frameKeeper = WindowFrameKeeper(window: window, store: store)
        frameKeeper.restore()
        panelWidths.onChange = { [weak self] in
            guard let self else { return }
            store.savePanelWidths(panelWidths)
        }
        tabBar.onSelect = { [weak self] index in self?.activate(index) }
        tabBar.onClose = { [weak self] index in self?.close(index) }
        tabBar.onNew = { [weak self] in self?.newTab() }
        tabBar.onMove = { [weak self] from, to in self?.moveTab(from: from, to: to) }
        content.onDropFolders = { [weak self] paths in self?.open(paths: paths, activate: paths.count - 1) }

        root.addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: TabBarView.height),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        window.contentView = root
        titlebar.mount()
    }

    required init?(coder: NSCoder) { nil }

    // MARK: Tabs

    func activate(_ index: Int) {
        guard let tab = tabs.activate(index) else { return }
        Log.window.info("show tab \(index, privacy: .public): \(tab.path?.string ?? "empty", privacy: .private)")
        if let welcome = tab.welcome {
            welcome.recents = store.recentRepositories
            welcome.openPaths = tabs.repositoryPaths
            welcome.refresh()
        }
        content.show(tab.view)
        tab.repository?.becameVisible()
        if let responder = tab.repository?.preferredFirstResponder ?? tab.welcome?.preferredFirstResponder { window?.makeFirstResponder(responder) }
        refreshTabBar()
    }

    private func moveTab(from: Int, to: Int) {
        guard tabs.move(from: from, to: to) else { return }
        refreshTabBar()
    }

    private func close(_ index: Int) {
        guard tabs.indices.contains(index) else { return }
        let tab = tabs[index]
        guard tab.repository?.hasUnsavedWork != true else {
            Task {
                if await settleEdits(in: [tab]), let index = tabs.index(of: tab) { close(index) }
            }
            return
        }
        Log.window.info("close tab \(index, privacy: .public): \(self.tabs[index].path?.string ?? "empty", privacy: .private)")
        if let path = tabs[index].path { closedTabs.push(path: path, index: index) }
        tabs[index].repository?.closed()
        guard let next = tabs.remove(at: index) else {
            newTab()
            return
        }
        activate(next)
    }

    /// A fetch starting or ending changes only how a tab looks, not which tabs the session restores.
    func refreshTabItems() {
        tabBar.items = tabs.barItems
    }

    func refreshTabBar() {
        tabBar.items = tabs.barItems
        tabBar.activeIndex = tabs.activeIndex
        if let active = tabs.active { window?.title = active.title }
        let session = tabs.session
        store.saveTabs(session.paths, active: session.active)
    }

    // MARK: Menu actions

    func newTab() {
        if let existing = tabs.welcomeIndex {
            activate(existing)
            return
        }
        let welcome = WelcomeView(settings: context.settings, discovery: context.discovery)
        welcome.onOpenPath = { [weak self] path, background in
            if background { self?.openInBackground(path) } else { self?.open(paths: [path], activate: 0) }
        }
        welcome.onChooseFolder = { [weak self] in self?.chooseFolder() }
        welcome.onClone = { [weak self] in self?.cloneRepository() }
        welcome.onNewRepository = { [weak self] in self?.newRepository() }
        welcome.onOpenSettings = { [weak self] in self?.openSettings(.general) }
        let tab = WindowTab(.welcome(welcome))
        activate(tabs.append(tab))
    }

    private func openRepository() {
        chooseFolder()
    }

    /// Asks for a folder, new or existing, makes it a repository and opens it in the tab.
    private func newRepository() {
        guard let window, window.attachedSheet == nil else { return }
        opener.chooseNewRepositoryFolder(for: window) { [weak self] folder in
            guard let self else { return }
            Task {
                do {
                    try await CreateRepositoryUseCase(gitPath: self.context.settings.gitExecutable, trace: self.context.trace).run(in: folder)
                    self.open(paths: [folder], activate: 0)
                    self.context.discovery.refresh()
                } catch {
                    self.opener.reportCreateFailure(error, folder: folder, on: window)
                }
            }
        }
    }

    private func cloneRepository() {
        Task { [weak self] in
            guard let window = self?.window, window.attachedSheet == nil, let context = self?.context else { return }
            let accounts = context.accounts.source
            var repositories: (@Sendable () async throws -> [RemoteRepository])?
            if context.accounts.entries(on: .gitHub).contains(where: { !$0.needsSignIn }) {
                repositories = { try await accounts.repositories(on: .gitHub) }
            }
            let sheet = CloneSheet(settings: context.settings, pasteboard: context.pasteboard, trace: context.trace, repositories: repositories)
            let avatars = context.avatars
            sheet.picker?.ownerAvatar = { avatars.image(owner: $0, on: .gitHub) }
            let destination = await sheet.run(on: window)
            if let destination {
                self?.open(paths: [destination], activate: 0)
                // A clone below a repository folder belongs in the suggestions at once, not only after the next scan.
                self?.context.discovery.refresh()
            }
        }
    }

    func closeTab() {
        // The last empty tab has nothing left to close but the window.
        if tabs.count == 1, tabs[0].welcome != nil {
            window?.performClose(nil)
            return
        }
        close(tabs.activeIndex)
    }

    private func selectNextTab() {
        TabRules.adjacentTab(from: tabs.activeIndex, count: tabs.count, forward: true).map(activate)
    }

    private func selectPreviousTab() {
        TabRules.adjacentTab(from: tabs.activeIndex, count: tabs.count, forward: false).map(activate)
    }

    /// ⌃⇥ and ⌃⇧⇥ from `TabSwitchingWindow`: handled only while another tab exists and the command bar is closed, so otherwise they keep their key view meaning.
    private func switchTab(forward: Bool) -> Bool {
        guard !commandBar.isOpen, TabRules.switchTab(tabCount: tabs.count) == nil else { return false }
        forward ? selectNextTab() : selectPreviousTab()
        return true
    }

    var recentRepositories: [FilePath] { store.recentRepositories }

    var diagnosticsNames: DiagnosticsExport.Names {
        var names = DiagnosticsExport.Names(repositoryPaths: (store.recentRepositories + tabs.tabs.compactMap(\.path)).map(\.string))
        for index in tabs.indices {
            guard let state = tabs[index].repository?.viewModel.state else { continue }
            names.repositoryPaths += [state.worktree.path.string, state.repository.mainWorktreePath.string, state.repository.commonDirectory.string] + state.snapshot.worktrees.map(\.worktree.path.string)
            names.refNames += state.snapshot.refs.refs.flatMap { [$0.shortName, $0.branchName].compactMap { $0 } } + state.snapshot.remotes.map(\.name)
        }
        return names
    }

    // MARK: Command bar

    /// The tab titles in order with the active index, and the active repository tab, for the commands in `MainWindowController+Commands`.
    private var commandTabs: (titles: [String], active: Int) { (tabs.barItems.map(\.title), tabs.activeIndex) }
    private var activeRepository: RepositoryViewController? { tabs.active?.repository }
    private func showTab(at index: Int) { activate(index) }

    // MARK: Unsaved edits

    var hasUnsavedWork: Bool { tabs.tabs.contains { $0.repository?.hasUnsavedWork == true } }

    /// Asks about the unsaved edits of every tab, each shown while its question is open; false when the user goes on editing one.
    func settleEdits() async -> Bool { await settleEdits(in: tabs.tabs) }

    private func settleEdits(in asked: [WindowTab]) async -> Bool {
        // A sheet already open has to be answered first.
        guard let window, window.attachedSheet == nil else { return false }
        for tab in asked {
            guard let repository = tab.repository, repository.hasUnsavedWork, let index = tabs.index(of: tab) else { continue }
            if index != tabs.activeIndex { activate(index) }
            window.makeKeyAndOrderFront(nil)
            if let editor = repository.diff.editor, await !editor.settle() { return false }
        }
        return true
    }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard hasUnsavedWork else { return true }
        Task { if await settleEdits() { sender.close() } }
        return false
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        titlebar.placeBesideTrafficLights()
        frameKeeper.windowShown()
    }

    func windowDidMove(_ notification: Notification) {
        frameKeeper.frameChanged()
    }

    func windowDidResize(_ notification: Notification) {
        frameKeeper.frameChanged()
    }

    func windowWillClose(_ notification: Notification) {
        frameKeeper.save()
        tabs.tabs.forEach { $0.repository?.closed() }
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        frameKeeper.fullScreenTransitionBegan()
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        frameKeeper.fullScreenTransitionBegan()
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        frameKeeper.fullScreenTransitionEnded()
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        frameKeeper.fullScreenTransitionEnded()
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        titlebar.followFullScreen()
        frameKeeper.fullScreenTransitionEnded()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        titlebar.followFullScreen()
        frameKeeper.fullScreenTransitionEnded()
    }

    // MARK: - Commands

    private func windowCommands() -> [Command] {
        let (titles, active) = commandTabs
        let several = TabRules.switchTab(tabCount: titles.count)
        return [
            Command(.newTab, action: .run { [weak self] in self?.newTab() }),
            Command(.newRepository, action: .run { [weak self] in self?.newRepository() }),
            Command(.openRepository, action: .run { [weak self] in self?.openRepository() }),
            Command(.clone, action: .run { [weak self] in self?.cloneRepository() }),
            Command(.closeTab, subtitle: titles.indices.contains(active) ? titles[active] : nil, action: .run { [weak self] in self?.closeTab() }),
            Command(.reopenClosedTab, blocker: TabRules.reopenTab(reopenableCount: closedTabs.reopenableCount()), action: .run { [weak self] in self?.reopenClosedTab() }),
            Command(.nextTab, blocker: several, action: .run { [weak self] in self?.selectNextTab() }),
            Command(.previousTab, blocker: several, action: .run { [weak self] in self?.selectPreviousTab() }),
        ] + numberedTabCommands(titles: titles) + [
            Command(.switchTab, blocker: several, action: .choose(placeholder: LocalizedStringResource("window.tabs.searchPlaceholder", defaultValue: "Search tabs", bundle: .module)) { [weak self] in
                titles.enumerated().map { index, title in
                    Command(id: "tab.\(index)", title: .verbatim(title), icon: .square, scope: .app, subtitle: index == active ? String(localized: "window.tabs.active", defaultValue: "Active", bundle: .module, comment: "Marks the current tab in the command bar's tab list.") : nil, action: .run { self?.showTab(at: index) })
                }
            }),
            Command(.settings, action: .run { [weak self] in self?.openSettings(nil) }),
        ] + updateCommands()
    }

    /// Only a build that can update itself offers the check; elsewhere the menu item stays disabled.
    private func updateCommands() -> [Command] {
        guard let updater = context.updater else { return [] }
        return [Command(.checkForUpdates, action: .run { updater.checkForUpdates() })]
    }

    /// ⌘1…⌘9: the first eight carry their tab's name, ⌘9 always says "Last tab".
    private func numberedTabCommands(titles: [String]) -> [Command] {
        CommandSpec.numberedTabs.enumerated().map { offset, spec in
            let number = offset + 1
            let index = TabRules.numberedTab(number, count: titles.count)
            let title: LocalizedStringResource? = number < 9 ? index.map { .verbatim(titles[$0]) } : nil
            return Command(spec, title: title, blocker: index == nil ? .noSuchTab : nil, action: .run { [weak self] in index.map { self?.showTab(at: $0) } })
        }
    }

    /// Repository commands of the active tab first, then the window's own. A tab without a repository only gets the window's.
    func allCommands() -> [Command] {
        (activeRepository?.allCommands() ?? []) + windowCommands()
    }

    /// The commands whose menu entries have a checkmark, by id; none in a tab without a repository.
    var checkedCommands: Set<String> { activeRepository?.checkedCommands ?? [] }

    func showCommandBar(_ sender: Any?) {
        guard let window else { return }
        commandBar.toggle(in: window, commands: allCommands())
    }

    /// A main-menu item whose `representedObject` is a command id runs that command of the active tab; one that takes an argument opens the command bar at its second list.
    func runMenuCommand(_ sender: NSMenuItem) {
        let commands = allCommands()
        guard let id = sender.representedObject as? String, let command = commands.first(where: { $0.id == id }), let window else { return }
        guard command.isEnabled else { return NSSound.beep() }
        switch command.action {
        case .run(let perform):
            command.logRun(from: "menu bar")
            if commandBar.isOpen { commandBar.close() }
            perform()
        case .choose:
            commandBar.open(in: window, commands: commands, step: command)
        }
    }
}

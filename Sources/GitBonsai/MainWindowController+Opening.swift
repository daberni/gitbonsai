import GitBonsaiCore
import System
import AppKit
import GitEngine

/// Opens repositories into tabs: from the launch, the saved session, a folder panel or the empty tab.
extension MainWindowController {
    // MARK: Opening

    /// Opens the launch arguments, or else the tabs of the last session, or else an empty tab; `folders` opened from Finder at launch join the session and the last one becomes active.
    func openInitialTabs(arguments: [FilePath], folders: [FilePath]) {
        let paths = (arguments.isEmpty ? store.openTabs : arguments) + folders
        let active = folders.isEmpty ? (arguments.isEmpty ? store.activeTab : 0) : paths.count - 1
        Task {
            let failed = await open(paths, activate: active)
            if tabs.isEmpty { newTab() }
            // The window appears once, with all tabs, their final names and the saved tab active.
            showWindow(nil)
            reportNotARepository(failed.filter { arguments.contains($0) || folders.contains($0) })
        }
    }

    func open(paths: [FilePath], activate index: Int) {
        Task { reportNotARepository(await open(paths, activate: index)) }
    }

    /// Opens each folder as a tab, in order, and returns the folders that lie in no repository. A folder inside a repository opens that repository; one that is already open is not opened twice.
    /// All folders are resolved before the first tab is added, so the tab row changes once.
    private func open(_ paths: [FilePath], activate index: Int) async -> [FilePath] {
        let worktrees = await opener.worktrees(containing: paths)
        let opened = worktrees.compactMap { $0 }.map { showRepository(at: $0) }
        if !opened.isEmpty { activate(opened[min(max(index, 0), opened.count - 1)]) }
        return zip(paths, worktrees).filter { $0.1 == nil }.map(\.0)
    }

    /// Adds the repository as a tab behind the others and keeps the active tab, so the empty tab can open several repositories in a row.
    func openInBackground(_ path: FilePath) {
        Task {
            guard let worktree = await opener.worktrees(containing: [path]).first ?? nil else { return reportNotARepository([path]) }
            _ = showRepository(at: worktree, replacingEmptyTab: false)
            refreshTabBar()
            tabs.active?.welcome?.openPaths = tabs.repositoryPaths
            tabs.active?.welcome?.recents = store.recentRepositories
        }
    }

    /// Reopens the most recently closed repository tab at its old place; one that is open again meanwhile is only shown.
    func reopenClosedTab() {
        guard let entry = closedTabs.pop() else { return NSSound.beep() }
        if let existing = tabs.index(showing: entry.path) { return activate(existing) }
        Task {
            guard let worktree = await opener.worktrees(containing: [entry.path]).first ?? nil else { return reportNotARepository([entry.path]) }
            store.noteOpened(worktree.path)
            if let existing = tabs.index(showing: worktree.path) { return activate(existing) }
            activate(tabs.insert(makeTab(for: worktree), at: entry.index))
        }
    }

    private func reportNotARepository(_ paths: [FilePath]) {
        for path in paths { Log.window.notice("not a repository: \(path.string, privacy: .private)") }
        guard let window else { return }
        for path in paths { opener.reportNotARepository(path, on: window) }
    }

    private func showRepository(at worktree: Worktree, replacingEmptyTab: Bool = true) -> Int {
        store.noteOpened(worktree.path)
        if let existing = tabs.index(showing: worktree.path) { return existing }
        Log.window.info("open tab \(worktree.path.string, privacy: .private)")
        let tab = makeTab(for: worktree)
        return replacingEmptyTab ? tabs.add(tab) : tabs.append(tab)
    }

    private func makeTab(for worktree: Worktree) -> WindowTab {
        let model = RepositoryViewModel(worktree: worktree, settings: context.settings, pullRequests: context.accounts.source)
        let controller = RepositoryViewController(context: TabContext(app: context, model: model))
        controller.commandBar = commandBar
        controller.panelWidths = panelWidths
        let tab = WindowTab(repository: controller)
        controller.onLoaded = { [weak tab] in tab?.isLoaded = true }
        controller.onSwitchWorktree = { [weak self, weak tab] worktree in
            guard let self, let tab, let index = tabs.index(of: tab) else { return nil }
            return showWorktree(worktree, inTab: index)
        }
        controller.onWorktreeReplaced = { [weak self] in self?.refreshTabBar() }
        controller.onFetchingChange = { [weak self] in self?.refreshTabItems() }
        return tab
    }

    /// The tab and everything loaded in it stay; only HEAD and the working directory change. A tab that already shows that worktree wins. Returns the tab that shows it now.
    private func showWorktree(_ worktree: Worktree, inTab index: Int) -> RepositoryViewController? {
        if let existing = tabs.index(showing: worktree.path) {
            activate(existing)
            tabs[existing].repository?.viewModel.loader.setNotes([.showingWorktree(worktree.path.name)])
            return tabs[existing].repository
        }
        tabs[index].repository?.switchWorktree(to: worktree)
        refreshTabBar()
        return tabs[index].repository
    }

    func chooseFolder() {
        guard let window else { return }
        opener.chooseFolders(for: window) { [weak self] paths in self?.open(paths: paths, activate: paths.count - 1) }
    }
}

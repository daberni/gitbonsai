import GitBonsaiCore
import System
import AppKit
import GitEngine

/// Opens repositories into tabs: from the launch, the saved session, a folder panel or the empty tab.
extension MainWindowController {
    // MARK: Opening

    /// Opens the launch arguments, or else the tabs of the last session, or else an empty tab; `folders` opened from Finder at launch join the session and the last one becomes active.
    /// A saved folder that cannot be opened keeps its tab, which says why.
    func openInitialTabs(arguments: [FilePath], folders: [FilePath]) {
        let saved = arguments.isEmpty ? store.openTabs : []
        let paths = saved + arguments + folders
        let active = folders.isEmpty ? (arguments.isEmpty ? store.activeTab : 0) : paths.count - 1
        Task {
            let resolved = await opener.resolve(paths)
            show(resolved, keepingFailed: saved.count, activate: active)
            if tabs.isEmpty { newTab() }
            // The window appears once, with all tabs, their final names and the saved tab active.
            showWindow(nil)
            reportFailures(of: Array(resolved.dropFirst(saved.count)))
        }
    }

    /// Opens each folder as a tab, in order, and reports those that cannot be opened. A folder inside a repository opens that repository; one that is already open is not opened twice.
    func open(paths: [FilePath], activate index: Int) {
        Task {
            let folders = await opener.resolve(paths)
            show(folders, activate: index)
            reportFailures(of: folders)
        }
    }

    /// Adds the tabs of the folders that could be opened, all at once so that the tab row changes once, and activates the one of the folder at `index`, or the last one. Of the first `keepingFailed` folders the others get a tab too.
    private func show(_ folders: [RepositoryOpener.Folder], keepingFailed: Int = 0, activate index: Int) {
        let shown = folders.enumerated().map { position, folder -> Int? in
            switch folder.worktree {
            case .success(let worktree): showRepository(at: worktree)
            case .failure(let error): position < keepingFailed ? tabs.append(makeUnopenedTab(for: folder.path, error: error)) : nil
            }
        }
        let wanted = shown.indices.contains(index) ? shown[index] : nil
        if let tab = wanted ?? shown.compactMap(\.self).last { activate(tab) }
    }

    /// Adds the repository as a tab behind the others and keeps the active tab, so the empty tab can open several repositories in a row.
    func openInBackground(_ path: FilePath) {
        Task {
            let folders = await opener.resolve([path])
            guard let worktree = try? folders.first?.worktree.get() else { return reportFailures(of: folders) }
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
            let folders = await opener.resolve([entry.path])
            guard let worktree = try? folders.first?.worktree.get() else { return reportFailures(of: folders) }
            store.noteOpened(worktree.path)
            if let existing = existingTab(for: worktree) { return activate(existing) }
            activate(tabs.insert(makeTab(for: worktree), at: entry.index))
        }
    }

    private func reportFailures(of folders: [RepositoryOpener.Folder]) {
        let failures = folders.compactMap { folder in folder.error.map { (path: folder.path, error: $0) } }
        for failure in failures { logFailure(failure.error, opening: failure.path) }
        guard !failures.isEmpty, let window else { return }
        opener.reportFailures(failures, on: window)
    }

    private func logFailure(_ error: any Error, opening path: FilePath) {
        Log.window.notice("cannot open \(path.string, privacy: .private): \(String(describing: error), privacy: .private)")
    }

    private func showRepository(at worktree: Worktree, replacingEmptyTab: Bool = true) -> Int {
        store.noteOpened(worktree.path)
        if let existing = existingTab(for: worktree) { return existing }
        Log.window.info("open tab \(worktree.path.string, privacy: .private)")
        let tab = makeTab(for: worktree)
        return replacingEmptyTab ? tabs.add(tab) : tabs.append(tab)
    }

    /// The tab of the worktree's folder; one that could not open it before shows the repository now.
    private func existingTab(for worktree: Worktree) -> Int? {
        guard let index = tabs.index(showing: worktree.path) else { return nil }
        if tabs[index].repository == nil { tabs.replace(at: index, with: makeTab(for: worktree)) }
        return index
    }

    private func makeUnopenedTab(for path: FilePath, error: any Error) -> WindowTab {
        logFailure(error, opening: path)
        let placeholder = EmptyStateView()
        placeholder.show(RepositoryOpener.placeholder(for: error, folder: path))
        let tab = WindowTab(.unopened(path, placeholder))
        placeholder.onAction = { [weak self, weak tab, weak placeholder] in
            guard let self, let tab, let placeholder else { return }
            retry(tab, showing: placeholder, path: path)
        }
        return tab
    }

    /// Opens the repository in the same tab, or shows why it still cannot be opened.
    private func retry(_ tab: WindowTab, showing placeholder: EmptyStateView, path: FilePath) {
        Task {
            guard let folder = await opener.resolve([path]).first, let index = tabs.index(of: tab) else { return }
            switch folder.worktree {
            case .failure(let error):
                logFailure(error, opening: path)
                placeholder.show(RepositoryOpener.placeholder(for: error, folder: path))
            case .success(let worktree):
                store.noteOpened(worktree.path)
                // The folder may lie in another repository by now, and that one may have a tab already.
                if worktree.path != path, let other = existingTab(for: worktree) {
                    let shown = tabs[other]
                    _ = tabs.remove(at: index)
                    tabs.index(of: shown).map(activate)
                } else {
                    tabs.replace(at: index, with: makeTab(for: worktree))
                    activate(index)
                }
            }
        }
    }

    private func makeTab(for worktree: Worktree) -> WindowTab {
        let model = RepositoryViewModel(worktree: worktree, settings: context.settings, pullRequests: context.accounts.source)
        let controller = RepositoryViewController(context: TabContext(app: context, model: model))
        controller.commandBar = commandBar
        controller.panelWidths = panelWidths
        let tab = WindowTab(.repository(controller))
        controller.onLoaded = { [weak tab] in tab?.isLoaded = true }
        controller.onSwitchWorktree = { [weak self, weak tab] worktree in
            guard let self, let tab, let index = tabs.index(of: tab) else { return nil }
            return showWorktree(worktree, inTab: index)
        }
        controller.onShowInGraph = { [weak self, weak tab, weak controller] commit in
            guard let self, let tab, let index = tabs.index(of: tab) else { return }
            activate(index)
            window?.makeKeyAndOrderFront(nil)
            controller?.history.navigate(to: commit)
        }
        controller.onQuestion = { [weak self, weak tab] in
            guard let self, let tab, let index = tabs.index(of: tab) else { return }
            activate(index)
            window?.makeKeyAndOrderFront(nil)
        }
        controller.onWorktreeReplaced = { [weak self] in self?.refreshTabBar() }
        controller.onFetchingChange = { [weak self] in self?.refreshTabItems() }
        return tab
    }

    /// The tab and everything loaded in it stay; only HEAD and the working directory change. A tab that already shows that worktree wins. Returns the tab that shows it now, or nil while unsaved work holds the switch back; it follows once the user has decided about it.
    private func showWorktree(_ worktree: Worktree, inTab index: Int) -> RepositoryViewController? {
        if let existing = existingTab(for: worktree) {
            activate(existing)
            tabs[existing].repository?.viewModel.loader.setNotes([.showingWorktree(worktree.path.name)])
            return tabs[existing].repository
        }
        let tab = tabs[index]
        if let repository = tab.repository, repository.hasUnsavedWork {
            repository.leaveWorktree { [weak self, weak tab] in
                guard let self, let index = tab.flatMap(tabs.index(of:)) else { return }
                _ = showWorktree(worktree, inTab: index)
            }
            return nil
        }
        tab.repository?.switchWorktree(to: worktree)
        refreshTabBar()
        return tabs[index].repository
    }

    func chooseFolder() {
        guard let window else { return }
        opener.chooseFolders(for: window) { [weak self] paths in self?.open(paths: paths, activate: paths.count - 1) }
    }
}

import AppKit
import GitBonsaiCore

/// Fills the status bar, and tells in a toast what only it would show while it is turned off.
extension RepositoryViewController {
    func wireStatusBar() {
        viewModel.onStatusLine = { [weak self] in self?.show($0) }
        context.repositoryContext.onWriteChange = { [weak self] in self?.showRunningCommand() }
        viewModel.state.size.onChange = { [weak self] in
            guard let self else { return }
            statusBar.size = viewModel.state.size.bytes
        }
        undo.history.onNewOffer = { [weak self] in self?.tellUndo($0) }
        statusBar.onScroll = { [weak self] event in
            guard let self, historyPane.current === history.view else { return }
            history.tableView.scrollWheel(with: event)
        }
        statusBar.makeMenu = { [weak self] in MenuAdapter.menu(self?.statusBarMenu() ?? []) }
    }

    func showRunningCommand() { statusBar.showRunning(context.repositoryContext.runningCommand) }

    /// Asks git for the repository's size once the history is loaded, and only while the status bar shows it.
    func readSizeIfShown() {
        guard didReportLoaded, context.settings.showsStatusBar, context.settings.statusBarSections.contains(.commitsAndSize) else { return }
        viewModel.state.size.readIfNeeded()
    }

    func statusBarMenu() -> [[MenuEntry]] {
        let settings = context.settings
        let sections = StatusBarSection.allCases.map { section in
            var entry = MenuEntry(section.title) { settings.statusBarSections.formSymmetricDifference([section]) }
            entry.isChecked = settings.statusBarSections.contains(section)
            return entry
        }
        let hide = MenuEntry(LocalizedStringResource("history.status.menu.hide", defaultValue: "Hide status bar", bundle: .module)) { settings.showsStatusBar = false }
        return [sections, [hide]]
    }

    private func show(_ line: StatusLine) {
        statusBar.line = line
        if let failure = line.failure, failure != toldFailure, !context.settings.showsStatusBar { prompter.toast(RefString(.verbatim(failure))) }
        toldFailure = line.failure
    }

    private func tellUndo(_ offer: UndoHistory.Offer) {
        guard !context.settings.showsStatusBar else { return }
        let history = undo.history
        toast.offer(RefString(.verbatim(offer.operation)), action: ToastAction(verbatim: undo.button.title) { history.undo() }) { history.pending == offer }
    }
}

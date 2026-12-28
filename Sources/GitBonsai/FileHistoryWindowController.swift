import GitBonsaiCore
import AppKit
import GitEngine

/// The history window of one file: its commits on the left, on the right the diff of the selected one or the whole file, there with blame when it is switched on.
@MainActor
final class FileHistoryWindowController: NSWindowController, NSWindowDelegate, NSSplitViewDelegate {
    let model: FileHistoryModel
    let diff: DiffViewController
    private let list = FileHistoryListView()
    var onShowInGraph: ((ObjectName) -> Void)?
    var onClosed: (() -> Void)?

    private let settings: AppSettings
    private let copier: CopyCommands
    private let split = NSSplitView()
    private let observers = NotificationObservers()
    /// The selection whose diff shows, which hands its mode and options on to the next.
    private var shown: FileSelection?
    /// The line of the next diff a click in the blame leads to.
    private var revealedLine: Int?

    init(context: TabContext, staging: StagingUseCase, copier: CopyCommands, start: FileHistoryModel.Start, parent: NSWindow?) {
        settings = context.settings
        self.copier = copier
        model = FileHistoryModel(state: context.model.state, start: start)
        let diffModel = DiffViewModel(worktree: context.model.state.worktree, trace: context.app.trace, preferences: DiffPreferences(defaults: context.app.persistence.defaults))
        diff = DiffViewController(staging: staging, model: diffModel, placement: .window)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Theme.FileHistory.windowSize), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: window)

        window.minSize = Theme.FileHistory.windowMinimumSize
        window.isReleasedWhenClosed = false
        window.delegate = self
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        model.onEvent = { [weak self] event in self?.handle(event) }
        list.onSelect = { [weak self] id in self?.model.select(id) }
        list.onRetry = { [weak self] in self?.model.retry() }
        list.menuItems = { [weak self] entry in
            guard let self, case .commit(let revision) = entry else { return [] }
            return MenuAdapter.items([commitItems(revision.id)])
        }
        diff.onStepFile = { [weak self] offset in self?.list.moveSelection(by: offset) }
        diff.onWrapsLinesChange = { [settings] in settings.wrapsLines = $0 }
        diff.blame.onSelect = { [weak self] origin, line in self?.show(origin, line: line) }
        diff.blame.menuItems = { [weak self] origin in self?.blameItems(origin) ?? [] }
        applySettings()
        observers.observe(AppSettings.didChange, object: settings) { [weak self] in self?.applySettings() }

        split.addArrangedSubview(list)
        split.addArrangedSubview(diff.view)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        window.contentView = split
        window.setContentSize(Theme.FileHistory.windowSize)
        split.setPosition(Theme.FileHistory.listWidth, ofDividerAt: 0)
        if let parent { window.setFrameOrigin(NSPoint(x: parent.frame.midX - window.frame.width / 2, y: parent.frame.midY - window.frame.height / 2)) } else { window.center() }
        window.initialFirstResponder = list.preferredFirstResponder
    }

    required init?(coder: NSCoder) { nil }

    /// Shows the file from `start` on; with `blames` the whole file with its blame.
    func open(_ start: FileHistoryModel.Start, blames: Bool) {
        shown = nil
        diff.close()
        diff.blame.isOn = blames
        model.open(start)
    }

    /// The repository was read again. The working tree may have changed without a new status.
    func refresh() {
        model.refresh()
        if case .uncommitted = model.selected { diff.reload() }
    }

    private func applySettings() {
        diff.wrapping = settings.wrapsLines ? .view : .none
    }

    // MARK: Following the model

    private func handle(_ event: FileHistoryModel.Event) {
        switch event {
        case .list:
            showTitle()
            list.show(model.entries, selected: model.selected, phase: model.phase)
        case .selection:
            list.show(model.entries, selected: model.selected, phase: model.phase)
            showDiff()
        }
    }

    private func showTitle() {
        let file = FileSelection(path: model.path, originalPath: nil, source: .unstaged)
        window?.title = String(localized: "files.history.title", defaultValue: "History of \(file.name)", bundle: .module, comment: "Title of a file's history window; the argument is the file name")
        let commits = model.entries.count { $0.id != .uncommitted }
        let count = String(localized: "common.commitCount", defaultValue: "\(commits) commits", bundle: .module)
        window?.subtitle = [file.directory, count].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func showDiff() {
        let line = revealedLine
        revealedLine = nil
        guard let selection = model.selected?.selection else {
            shown = nil
            return diff.close()
        }
        // Mode and options belong to the window, not to one commit.
        if let shown { diff.model.keepSettings(in: [shown: selection]) } else if diff.blame.isOn { diff.model.start(selection, in: .file) }
        shown = selection
        diff.show(selection) { [weak self] in
            if let line { self?.diff.reveal(line: line) }
        }
    }

    // MARK: Blame

    private func show(_ origin: Blame.Origin, line: Int) {
        guard let commit = origin.commit else { return }
        revealedLine = line
        model.select(Blame.Version(commit: commit, path: origin.path))
    }

    private func blameItems(_ origin: Blame.Origin) -> [NSMenuItem] {
        guard let commit = origin.commit else { return [] }
        let created = origin.previous == nil ? String(localized: "files.history.noPreviousVersion", defaultValue: "This Commit created the file", bundle: .module, comment: "Why Blame previous Version is disabled") : nil
        let previous = MenuEntry.action(LocalizedStringResource("files.history.blamePrevious", defaultValue: "Blame previous Version", bundle: .module), disabledBecause: created) { [weak self] in
            if let version = origin.previous { self?.model.select(version) }
        }
        return MenuAdapter.items([[previous], commitItems(commit)])
    }

    private func commitItems(_ commit: ObjectName) -> [MenuEntry] {
        let graph = MenuEntry(LocalizedStringResource("files.history.showInGraph", defaultValue: "Show Commit in graph", bundle: .module)) { [weak self] in self?.onShowInGraph?(commit) }
        return [graph, copier.sha(commit)]
    }

    // MARK: Window

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        Theme.FileHistory.listMinimumWidth
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        splitView.bounds.width - Theme.FileHistory.diffMinimumWidth
    }

    func windowWillClose(_ notification: Notification) {
        model.close()
        diff.close()
        onClosed?()
    }
}

import GitBonsaiCore
import System
import AppKit
import GitEngine
import Foundation

/// The content of one repository tab. It puts toolbar, sidebar, history, detail panel and status line together and routes the view model's changes to them.
@MainActor
final class RepositoryViewController: NSObject {
    // MARK: - Tab

    /// What the tab's controllers share; created by the window for this tab.
    let context: TabContext
    let viewModel: RepositoryViewModel
    /// The worktree this tab shows; changes when the tab moves to another worktree.
    var repositoryPath: FilePath { viewModel.state.worktree.path }
    var name: String { viewModel.repositoryName }

    /// Called once, when the first full load has finished and the initial selection is set.
    var onLoaded: (() -> Void)?
    /// A worktree was chosen. The window decides whether this tab moves there or another tab already shows it, and returns the tab that shows it now.
    var onSwitchWorktree: ((Worktree) -> RepositoryViewController?)? {
        didSet { checkout.onSwitchWorktree = { [weak self] worktree in self?.onSwitchWorktree?(worktree)?.checkout } }
    }
    /// A history window leads to a commit: the window shows this tab and the commit in its graph.
    var onShowInGraph: ((ObjectName) -> Void)?
    /// A question about to be asked needs this tab in front.
    var onQuestion: (() -> Void)?
    /// The shown worktree was removed outside the app and the tab moved to the main worktree.
    var onWorktreeReplaced: (() -> Void)?
    /// A fetch started, moved on or ended; the tab row shows it.
    var onFetchingChange: (() -> Void)?
    var isFetching = false
    /// How far the running fetch has come; nil while git reports no share yet.
    var fetchProgress: Double? { viewModel.state.remoteActivity.fetchProgress }
    private(set) var didReportLoaded = false
    var selectsHeadAfterLoad = false
    /// Set only on the command line of a benchmark: the changed files open as soon as the working directory first shows.
    lazy var opensChangedFiles = context.app.persistence.defaults.bool(forKey: "opensChangedFiles")

    // MARK: - Views and controllers

    let view: NSView = FillView(color: Theme.surface1)
    /// The history column shows the graph, or the diff or conflict view of one file in its place.
    let historyPane = HistoryPaneView()
    let toolbar = RepositoryToolbar()
    let sidebar: SidebarView
    let sidebarModel: SidebarModel
    private(set) lazy var tagPanel = PanelController(source: TagPanelSource(controller: self))
    private(set) lazy var stashPanel = PanelController(source: StashPanelSource(controller: self))
    let history: HistoryViewController
    let detail: DetailView
    let commitFormController: CommitFormController
    let operationBanner: OperationBannerController
    let undo: UndoButton
    let statusBar: StatusBarView
    /// The failed read last told in a toast, so a history that stays unreadable is told once.
    var toldFailure: String?

    /// Detail panel, and below it the commit form for the working directory.
    let rightColumn: ColumnWithBottomBar
    let historyColumn: HistoryColumnView
    let split: PanelSplitView
    /// The panel widths of the window, shared with its other tabs.
    var panelWidths: PanelWidths {
        get { split.widths }
        set { split.widths = newValue }
    }
    var preferredFirstResponder: NSView { history.tableView }

    let diff: DiffViewController
    /// Takes the diff's place for a file with unresolved conflicts.
    let conflicts: ConflictViewController

    var toast: Toast { context.toast }
    var prompter: any Prompting { context.prompter }
    /// The window's command bar, for commands of the tab that continue in a second list; the window sets it.
    weak var commandBar: CommandBarController?

    // MARK: - Selection and refresh

    /// The commits the detail panel shows, in history order; a different set is a navigation.
    var shownSelection: [ObjectName]?
    /// The detail panel's content while several commits are selected.
    var comparison: ComparisonDetail?
    let conflictStatus: ConflictStatus
    let conflictResolution: ConflictResolutionUseCase
    let conflictTools: ConflictToolsUseCase

    /// The status as of the last read this tab handled; each read is compared against it. Reads, not every `snapshotChanged`, since the working directory row a status change redraws arrives with the read's rows.
    private var status: RepositoryStatus?
    /// The working directory panel was shown afresh during the reconcile under way, so its end need not read it again.
    private var workingDirectoryShownDuringReconcile = false
    /// App-wide notifications the tab follows: sign-ins and activations ask for the pull requests again, arriving avatars redraw the sidebar.
    let appObservers = NotificationObservers()

    // MARK: - Local operations

    let checkout: CheckoutUseCase
    let createBranch: CreateBranchUseCase
    let createWorktree: CreateWorktreeUseCase
    var isShowingBranchWorktreeSheet = false
    let mergeBranch: MergeUseCase
    let renameBranch: RenameBranchUseCase
    let setBranchUpstream: SetBranchUpstreamUseCase
    let deleteBranch: DeleteBranchUseCase
    let fastForward: FastForwardUseCase
    let lockWorktree: WorktreeLockUseCase
    let removeWorktree: RemoveWorktreeUseCase

    let staging: StagingUseCase
    let editFile: EditFileUseCase
    let interactiveRebase: InteractiveRebaseUseCase
    let rebaseOnto: RebaseOntoUseCase
    let cherryPick: CherryPickUseCase
    let revertCommit: RevertCommitUseCase
    let reset: ResetUseCase
    let savePatch: SavePatchUseCase
    let squash: SquashUseCase
    let inlineReword: RewordUseCase

    // MARK: - Remotes and synchronization

    let fetch: FetchUseCase
    let pull: PullUseCase
    let push: PushUseCase

    let editRemote: EditRemoteUseCase
    let removeRemote: RemoveRemoteUseCase

    // MARK: - Tags and stashes

    let createTag: CreateTagUseCase
    let syncTag: SyncTagUseCase
    let deleteTag: DeleteTagUseCase

    let createStash: CreateStashUseCase
    let applyStash: ApplyStashUseCase
    let dropStash: DropStashUseCase
    let branchFromStash: BranchFromStashUseCase

    // MARK: - Menus

    let openRepository: OpenRepositoryCommands
    let copyCommands: CopyCommands
    let remoteLinks: RemoteLinkMenus

    private(set) lazy var fileMenus = makeFileMenus()
    let fileHistory: FileHistoryWindows

    // MARK: - Initialization

    /// Builds the tab's parts and controllers, each with the context and, where it reads them, the tab's state, and starts loading.
    init(context: TabContext) {
        self.context = context
        viewModel = context.model
        let model = context.model
        sidebar = SidebarView(sessions: context.app.sessions)
        sidebarModel = SidebarModel(state: model.state, avatars: context.app.avatars)
        copyCommands = CopyCommands(pasteboard: context.app.pasteboard, prompter: context.prompter)
        detail = DetailView(model: DetailViewModel(worktree: model.state.worktree), avatars: context.app.avatars, copier: copyCommands)
        history = HistoryViewController(context: context)
        checkout = CheckoutUseCase(context: context.repositoryContext, upstreamUpdate: UpstreamUpdateUseCase(context: context.repositoryContext))
        interactiveRebase = InteractiveRebaseUseCase(context: context.repositoryContext)
        rebaseOnto = RebaseOntoUseCase(context: context.repositoryContext, interactive: interactiveRebase)
        cherryPick = CherryPickUseCase(context: context.repositoryContext)
        revertCommit = RevertCommitUseCase(context: context.repositoryContext)
        reset = ResetUseCase(context: context.repositoryContext)
        savePatch = SavePatchUseCase(repository: context.repositoryContext.repository)
        squash = SquashUseCase(context: context.repositoryContext, interactiveRebase: interactiveRebase)
        fetch = FetchUseCase(context: context.repositoryContext)
        pull = PullUseCase(context: context.repositoryContext, checkout: checkout)
        push = PushUseCase(context: context.repositoryContext, fetchUseCase: fetch, pull: pull)
        fastForward = FastForwardUseCase(context: context.repositoryContext)
        operationBanner = OperationBannerController(context: context)
        undo = UndoButton(context: context)
        statusBar = StatusBarView(undoButton: undo.button)
        openRepository = OpenRepositoryCommands(settings: context.settings)
        remoteLinks = RemoteLinkMenus(links: RemoteLinkUseCase(context: context.repositoryContext), copier: copyCommands)
        staging = StagingUseCase(context: context.repositoryContext, trash: context.app.trash)
        fileHistory = FileHistoryWindows(context: context, staging: staging, copier: copyCommands)
        conflictStatus = ConflictStatus(state: viewModel.state)
        conflictResolution = ConflictResolutionUseCase(context: context.repositoryContext)
        conflictTools = ConflictToolsUseCase(context: context.repositoryContext)
        let commit = CommitUseCase(context: context.repositoryContext)
        commitFormController = CommitFormController(model: model, useCase: commit)
        createTag = CreateTagUseCase(context: context.repositoryContext)
        syncTag = SyncTagUseCase(context: context.repositoryContext)
        deleteTag = DeleteTagUseCase(context: context.repositoryContext)
        createStash = CreateStashUseCase(context: context.repositoryContext)
        applyStash = ApplyStashUseCase(context: context.repositoryContext)
        dropStash = DropStashUseCase(context: context.repositoryContext)
        branchFromStash = BranchFromStashUseCase(context: context.repositoryContext)
        editRemote = EditRemoteUseCase(context: context.repositoryContext)
        removeRemote = RemoveRemoteUseCase(context: context.repositoryContext)
        createBranch = CreateBranchUseCase(context: context.repositoryContext, checkout: checkout)
        createWorktree = CreateWorktreeUseCase(context: context.repositoryContext)
        mergeBranch = MergeUseCase(context: context.repositoryContext)
        renameBranch = RenameBranchUseCase(context: context.repositoryContext)
        setBranchUpstream = SetBranchUpstreamUseCase(context: context.repositoryContext)
        deleteBranch = DeleteBranchUseCase(context: context.repositoryContext)
        lockWorktree = WorktreeLockUseCase(context: context.repositoryContext)
        removeWorktree = RemoveWorktreeUseCase(context: context.repositoryContext)
        let diffModel = DiffViewModel(worktree: model.state.worktree, trace: context.app.trace, preferences: DiffPreferences(defaults: context.app.persistence.defaults))
        diff = DiffViewController(staging: staging, model: diffModel)
        editFile = EditFileUseCase(context: context.repositoryContext)
        conflicts = ConflictViewController(context: context, resolver: conflictResolution, tools: conflictTools)
        inlineReword = RewordUseCase(context: context.repositoryContext, host: detail, rebase: interactiveRebase)
        historyColumn = HistoryColumnView(banner: operationBanner.view, pane: historyPane)
        rightColumn = ColumnWithBottomBar(content: detail, bar: commitFormController.view)
        split = PanelSplitView(sidebar: GlassPanelView(content: sidebar, side: .leading), history: historyColumn, detail: GlassPanelView(content: rightColumn, side: .trailing))
        super.init()
        commit.delegate = self
        context.lifecycle.view = view
        wire()
        layout()
        viewModel.loader.onChange = { [weak self] change in self?.route(change) }

        applySettings()
        historyPane.show(history.view)
        detail.showNothing()
        showPanelToggles()
        viewModel.loader.load()

        // File watching, reconciling and automatic fetches; the lifecycle owns them and stops them when the tab closes.
        let lifecycle = context.lifecycle
        let autoFetch = AutoFetchScheduler(fetch: { [weak self] in await self?.fetch.fetch(.allRemotes, background: true) }, lastFetch: { [weak self] in self?.viewModel.loader.lastFetch }, situation: { [weak self] in await self?.autoFetchSituation() ?? .init(hasRemote: false, operationInProgress: false, fetchRunning: false) }, isVisible: { [weak lifecycle] in lifecycle?.isVisible ?? false }, settings: context.settings, trace: context.app.trace)
        let reconciler = TabReconciler(name: viewModel.repositoryName, refresh: { [weak self] in
            self?.workingDirectoryShownDuringReconcile = false
            return await self?.viewModel.loader.reconcile() ?? .loading
        }, isVisible: { [weak lifecycle] in lifecycle?.isVisible ?? false }, trace: context.app.trace)
        reconciler.onReconciled = { [weak self] in self?.reconciled() }
        lifecycle.start(autoFetch: autoFetch, reconciler: reconciler)
        lifecycle.watch(viewModel.state.worktree)
    }

    private func makeFileMenus() -> FileMenus {
        let restoration = RestoreFilesUseCase(context: context.repositoryContext)
        restoration.delegate = self
        let reversion = RevertFileChangesUseCase(context: context.repositoryContext)
        reversion.delegate = self
        let ignoring = IgnoreFilesUseCase(context: context.repositoryContext)
        ignoring.delegate = self
        return FileMenus(context: context, copy: copyCommands, staging: staging, ignoring: ignoring, history: fileHistory, restoration: restoration, reversion: reversion) { [weak self] paths in
            guard let self else { return [] }
            return conflictMenu(for: paths, sides: viewModel.state.conflictSides)
        } edit: { [weak self] in
            self?.edit($0)
        } reportOpenError: { [weak self] in
            self?.reportOpenInEditorError($0)
        }
    }

    /// The tab became the one its window shows.
    func becameVisible() {
        context.lifecycle.becameVisible()
    }

    /// An open diff stays while its file still has changes there and, for a commit, while the commit is still in the history. A comparison of two revisions never changes, so it is not read again.
    private func reconciled() {
        let files = detail.files.selectedFiles
        let commitGone = files.contains { if case .commit(let commit, _) = $0.source { viewModel.state.history.rowIndex(of: commit.id) == nil } else { false } }
        let isWorking = files.contains { $0.isStageable || $0.isUnstageable }
        if commitGone {
            showGraph()
        } else if isWorking {
            if historyPane.current === conflicts.view { conflicts.reload() } else { diff.reload() }
        }
        // Editing an already changed file keeps its status line, so the working directory's line counts are read again unless the status read already refreshed them.
        if !workingDirectoryShownDuringReconcile {
            if let comparison, comparison.workingTreeBase != nil {
                comparison.workingTreeChanged()
            } else {
                refreshWorkingDirectoryCounts()
            }
        }
        workingDirectoryShownDuringReconcile = false
        context.app.avatars.remotesMayHaveChanged(in: viewModel.state.repository)
    }

    /// A remote counts once it is configured, before anything was fetched from it.
    func showRemoteState() {
        let branch = viewModel.state.currentBranchState
        let lacksUpstream = branch != nil && branch?.upstream == nil && !viewModel.state.snapshot.remotes.isEmpty
        toolbar.showRemoteActions(commandState, branch: branch, lacksUpstream: lacksUpstream, running: viewModel.state.remoteActivity.runningKinds)
        let fetching = viewModel.state.remoteActivity.isActive(.fetch)
        if fetching != isFetching {
            isFetching = fetching
            onFetchingChange?()
        }
    }

    private func autoFetchSituation() async -> AutoFetchPolicy.Situation {
        let repository = viewModel.state.repository
        let worktree = viewModel.state.worktree
        let hasRemote = await (try? repository.remotes())?.isEmpty == false
        let operation = await worktree.operationInProgress()
        return AutoFetchPolicy.Situation(hasRemote: hasRemote, operationInProgress: operation != nil, fetchRunning: viewModel.state.remoteActivity.isActive)
    }

    /// The tab closed or its window did: nothing of it runs any more.
    func closed() {
        conflicts.closeWindows()
        fileHistory.closeAll()
        context.lifecycle.close()
    }

    func switchWorktree(to worktree: Worktree) {
        viewModel.loader.switchWorktree(to: worktree)
        context.lifecycle.watch(worktree)
    }

    // MARK: Binding

    private func route(_ change: RepositoryLoader.Change) {
        switch change {
        case .rowsAppended(let range):
            history.rowsAppended(range)
        case .rowsShifted:
            history.rowsShifted()
        // A checkout or worktree switch moves the working tree on purpose: even the same row selected again is a navigation.
        case .reset(let focus):
            if focus == .current { shownSelection = nil }
            history.rowsReset(focus: focus)
        case .rowsRebuilt(let diff, let focus):
            if focus == .current { shownSelection = nil }
            history.rowsRebuilt(diff, focus: focus)
        case .snapshotChanged:
            snapshotChanged()
            showRemoteState()
        case .repositoryRead(let previousOperation):
            repositoryRead(previousOperation: previousOperation)
        case .worktreeSwitched(let worktree):
            commitFormController.select(.commit)
            panelsShow(worktree)
            operationBanner.update()
        case .worktreeReplaced(let worktree):
            context.lifecycle.watch(worktree)
            onWorktreeReplaced?()
        case .remoteTagsChanged:
            tagPanel.contentChanged()
        case .pullRequestsChanged:
            sidebar.reload(from: sidebarModel)
            history.metadataChanged()
            detail.pullRequestsChanged()
        }
    }

    /// The panels' models belong to one worktree; another one gets new ones, and what the panels showed closes.
    private func panelsShow(_ worktree: Worktree) {
        detail.use(DetailViewModel(worktree: worktree))
        let diffModel = DiffViewModel(worktree: worktree, trace: context.app.trace, preferences: DiffPreferences(defaults: context.app.persistence.defaults))
        diff.use(diffModel)
        conflicts.use(ConflictModel(worktree: worktree))
        fileHistory.closeAll()
    }

    /// The refs, stashes, worktrees or status changed: the sidebar and the pills on the visible rows follow.
    private func snapshotChanged() {
        toolbar.onBranch = CommandRules.newBranch(head: viewModel.state.headSHA) == nil ? { [weak self] in self?.showBranchCreation(from: nil) } : nil
        sidebar.reload(from: sidebarModel)
        history.metadataChanged()
        if tagPanel.isShown { tagPanel.contentChanged() }
    }

    private func repositoryRead(previousOperation: OperationProgress?) {
        // A read also settles which commits HEAD reaches, which greys the others.
        history.metadataChanged()
        let previous = status
        status = viewModel.state.status
        conflicts.statusChanged()
        fileHistory.refresh()
        commitFormController.updateButton()
        if viewModel.state.status != previous {
            conflictStatus.update()
            if let comparison, comparison.workingTreeBase != nil {
                comparison.workingTreeChanged()
                workingDirectoryShownDuringReconcile = true
            }
            // The working directory lists follow every change of the status, for instance after staging.
            if let selection = history.singleSelection, selection.kind == .wip {
                showDetail(for: selection.row, keepingFile: true)
                workingDirectoryShownDuringReconcile = true
            }
        }
        showRemoteState()
        operationBanner.update()
        let operation = viewModel.state.operationProgress
        if (previousOperation?.isEditStop == true) != (operation?.isEditStop == true) {
            rightColumn.showsBar = showsCommitForm(at: history.singleSelection?.row)
        }
        // An edit stop waits for the stopped commit to be amended: the commit form turns Amend on, the banner's Continue goes on afterwards.
        if operation?.isEditStop == true, previousOperation != operation { amendAtEditStop() }
        if previousOperation != nil, operation == nil { operationEnded() }
        undo.update()
        selectHeadIfLoaded()
        toolbar.showStash(blocker: CommandRules.stash(commandState))
        toolbar.onPop = CommandRules.pop(commandState) == nil ? { [weak self] in self?.applyStash.popNewest() } : nil
        if tagPanel.isShown { Task { await viewModel.loader.reloadRemoteTags() } }
        viewModel.loader.refreshPullRequests(force: false)
        if stashPanel.isShown { stashPanel.contentChanged() }
        reportLoadedOnce()
        readSizeIfShown()
    }

    /// Staging or discarding a hunk can leave the status as it was while the line counts change, so the list is read again regardless.
    func refreshWorkingDirectoryCounts() {
        guard let selection = history.singleSelection, selection.kind == .wip else { return }
        showDetail(for: selection.row, keepingFile: true)
    }

    private func reportLoadedOnce() {
        guard !didReportLoaded, !viewModel.loader.isLoading else { return }
        didReportLoaded = true
        context.lifecycle.loaded()
        onLoaded?()
    }

    // MARK: - Commands

    var commandState: CommandRules.State { viewModel.state.commandState }

    /// The order the command bar uses when the search field is empty.
    private lazy var commandProviders: [any CommandProvider] = [
        fetch,
        pull,
        push,
        checkout,
        fastForward,
        createBranch,
        createStash,
        applyStash,
        staging,
        interactiveRebase,
        squash,
        operationBanner,
        conflicts,
        diff,
        CommandGroup { [weak self] _ in
            guard let self else { return [] }
            return history.goToRefCommands(sidebar: sidebar, checkout: checkout) { [weak self] path in self?.switchToWorktree(at: path) }
        },
        CommandGroup { [weak self] state in self?.history.relativeCommands(state) ?? [] },
        CommandGroup { [weak self] state in
            guard let self else { return [] }
            return commitFormController.commands(state) { [weak self] operation in self?.showCommitForm(operation) }
        },
        CommandGroup { [weak self] _ in
            guard let self else { return [] }
            return [inlineReword.editMessageCommand(for: history.selectedCommitForMessage, branch: viewModel.state.currentBranch)]
        },
        CommandGroup { [weak self] _ in self?.worktreeSwitchCommands() ?? [] },
        CommandGroup { [weak self] _ in self?.searchCommands() ?? [] },
        CommandGroup { [weak self] _ in
            guard let self else { return [] }
            return openRepository.commands(in: repositoryPath)
        },
        copyCommands,
        fileHistory,
        CommandGroup { [weak self] _ in self?.viewCommands() ?? [] },
        CommandGroup { [weak self] _ in
            guard let self else { return [] }
            return staging.fileCommands(for: detail.files.focusedFiles) + diff.stagingCommands()
        },
    ]

    func allCommands() -> [Command] {
        let state = commandState
        return commandProviders.flatMap { $0.commands(state) }
    }

    // MARK: View

    private func viewCommands() -> [Command] {
        let settings = context.settings
        return [
            Command(.toggleLineWrapping, action: .run { settings.wrapsLines.toggle() }),
            Command(.toggleSidebar, action: .run { [weak self] in self?.split.toggleSidebar() }),
            Command(.toggleDetail, action: .run { [weak self] in self?.split.toggleDetail() }),
            Command(.toggleStatusBar, action: .run { settings.showsStatusBar.toggle() }),
        ]
    }

    /// The settings and panels that are on, for the checkmarks in the View menu.
    var checkedCommands: Set<String> {
        var checked: [CommandSpec] = []
        if context.settings.wrapsLines { checked.append(.toggleLineWrapping) }
        if split.showsSidebar { checked.append(.toggleSidebar) }
        if split.showsDetail { checked.append(.toggleDetail) }
        if context.settings.showsStatusBar { checked.append(.toggleStatusBar) }
        return Set(checked.map(\.id))
    }

    private func searchCommands() -> [Command] {
        [Command(.search, action: .run { [weak self] in
            guard let self else { return }
            toolbar.focusSearch()
        })]
    }
}

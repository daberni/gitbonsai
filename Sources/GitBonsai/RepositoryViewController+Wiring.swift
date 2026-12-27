import GitBonsaiCore
import AppKit
import GitEngine
import Hosting

/// Connects the tab's parts and controllers to each other.
extension RepositoryViewController {
    func sidebarMenu(for subject: SidebarMenuSubject) -> [[MenuEntry]] {
        switch subject {
        case .branch(let ref): menuGuardingHeadMoves(branchMenuSections(ref, in: .sidebar).groups)
        case .worktree(let info, let isCurrent): menuGuardingHeadMoves(worktreeMenuSections(info.worktree, isShown: isCurrent).groups)
        case .remote(let remote): remoteMenu(remote)
        }
    }

    func menuGuardingHeadMoves(_ groups: [[MenuEntry]]) -> [[MenuEntry]] {
        let reason = CommandRules.movingHead(operation: viewModel.state.operationProgress?.kind)?.reason.text
        return MenuEntry.blockingHeadMoves(groups, because: reason)
    }

    // MARK: Wiring

    func wire() {
        toolbar.fetchMenu = { [weak self] in
            guard let self else { return MenuAdapter.menu([]) }
            return MenuAdapter.menu(fetch.toolbarMenu(commandState))
        }
        toolbar.pullMenu = { [weak self] in
            guard let self else { return NSMenu() }
            return MenuAdapter.menu(pull.toolbarMenu(commandState))
        }
        toolbar.pushMenu = { [weak self] in
            guard let self else { return NSMenu() }
            return MenuAdapter.menu(push.toolbarMenu(commandState))
        }
        toolbar.stashMenu = { [weak self] in
            guard let self else { return NSMenu() }
            return MenuAdapter.menu(createStash.toolbarMenu(commandState))
        }
        toolbar.editorMenu = { [weak self] in
            guard let self else { return NSMenu() }
            return openRepository.editorMenu(in: repositoryPath)
        }
        toolbar.openInMenu = { [weak self] in
            guard let self else { return NSMenu() }
            return openRepository.openInMenu(in: repositoryPath)
        }
        viewModel.state.remoteActivity.onChange = { [weak self] in self?.showRemoteState() }
        viewModel.state.remoteActivity.onFetchProgress = { [weak self] in self?.onFetchingChange?() }
        viewModel.state.remoteFetch.onChange = { [weak self] in
            guard let self else { return }
            sidebar.reload(from: sidebarModel)
        }
        toolbar.onCancelRemote = { [weak self] kind in self?.viewModel.state.remoteActivity.cancel(kind) }
        history.connect(searchField: toolbar.searchField)

        sidebar.onSelectCommit = { [weak self] sha in self?.history.navigate(to: sha) }
        sidebar.onCheckout = { [weak self] target in self?.checkout.perform(target) }
        sidebar.onSwitchWorktree = { [weak self] info in _ = self?.onSwitchWorktree?(info.worktree) }
        sidebar.onOpenPanel = { [weak self] panel, anchor in
            guard let self else { return }
            switch panel {
            case .tags: tagPanel.show(relativeTo: anchor, of: sidebar.outlineView)
            case .stashes: stashPanel.show(relativeTo: anchor, of: sidebar.outlineView)
            }
        }
        sidebar.menuItems = { [weak self] subject in MenuAdapter.items(self?.sidebarMenu(for: subject) ?? []) }
        tagPanel.list.menuItems = { [weak self] name in MenuAdapter.items(self?.tagMenu(.tag(name)) ?? []) }
        stashPanel.list.menuItems = { [weak self] id in MenuAdapter.items(self?.stashMenu(ObjectName(id)) ?? []) }
        sidebar.onNewBranch = { [weak self] in self?.showBranchCreation(from: nil) }
        sidebar.onNewWorktree = { [weak self] in self?.showWorktreeCreation(from: nil) }
        sidebar.onAddRemote = { [weak self] in self?.editRemote.add() }

        history.onSelect = { [weak self] row in self?.selectionChanged(to: row) }
        history.onActivate = { [weak self] id, pill in
            guard let self else { return }
            switch pill {
            case nil: checkout.activate(commit: id, branch: nil)
            case .branch(let name)?: checkout.activate(commit: id, branch: name)
            case .worktree(let path)?: switchToWorktree(at: path)
            case .tag?, .detachedHead?, .other?: break
            }
        }
        history.menuItems = { [weak self] id in MenuAdapter.items(self?.rowMenu(for: id) ?? []) }
        squash.selectedCommitIDs = { [weak self] in
            guard let self else { return [] }
            return history.selectedRows.filter { self.viewModel.state.history.commits.indices.contains($0) && (self.viewModel.state.history.kinds[$0] == .commit || self.viewModel.state.history.kinds[$0] == .merge) }.map { self.viewModel.state.history.commits[$0].id }
        }
        history.tableView.onRelative = { [weak self] parent in self?.history.goToRelative(parent ? .parent : .child, commandBar: self?.commandBar) }
        history.pillMenuItems = { [weak self] id, ref in MenuAdapter.items(self?.pillMenu(for: id, ref: ref) ?? []) }

        detail.onNavigate = { [weak self] sha in self?.history.navigate(to: sha) }
        detail.files.onSelectFiles = { [weak self] files in self?.showDiff(files) }
        detail.files.onFilesReplaced = { [weak self] models in self?.moveOpenFiles(to: models) }
        detail.files.onStage = { [weak self] paths in self?.staging.stage(paths) }
        detail.files.onUnstage = { [weak self] files in self?.staging.unstage(files) }
        detail.files.onToggleLayout = { [weak self] in
            guard let settings = self?.context.settings else { return }
            settings.fileListLayout = settings.fileListLayout == .flat ? .tree : .flat
        }
        applySettings()
        appObservers.observe(AppSettings.didChange, object: context.settings) { [weak self] in self?.applySettings() }
        detail.files.onToggleFiles = { [weak self] in
            guard let self else { return }
            staging.toggleFiles(detail.files.focusedFiles)
        }
        detail.files.onDiscard = { [weak self] files in self?.staging.discard(files) }
        detail.onDiscardAll = { [weak self] scope in self?.staging.discardAll(scope) }
        detail.files.onDiscardAll = { [weak self] scope in self?.staging.discardAll(scope) }
        detail.files.fileMenuItems = { [weak self] files in MenuAdapter.items(self?.fileMenus.fileMenu(for: files.map(\.target)) ?? []) }
        detail.messageAccess = { [weak self] commit in self?.interactiveRebase.rewordAccess(for: commit) }
        detail.pullRequestsAt = { [weak self] commit in self?.pullRequests(at: commit) ?? [] }
        appObservers.observe(AccountsModel.didChange, object: context.app.accounts) { [weak self] in self?.viewModel.loader.reloadPullRequests() }
        appObservers.observe(AvatarStore.didChange) { [weak self] in
            guard let self else { return }
            sidebar.reload(from: sidebarModel)
        }
        appObservers.observe(NSApplication.didBecomeActiveNotification) { [weak self] in self?.viewModel.loader.refreshPullRequests(force: true) }
        detail.onEditMessage = { [weak self] in
            guard let self else { return }
            guard let commit = history.selectedCommitForMessage else { return NSSound.beep() }
            inlineReword.begin(commit)
        }
        inlineReword.reveal = { [weak self] commit in
            guard let history = self?.history, history.selectedCommitForMessage?.id != commit.id else { return }
            history.navigate(to: commit.id)
        }
        inlineReword.onRewritten = { [weak self] old, new in self?.history.followRewrite(of: old, to: new) }
        inlineReword.onClosed = { [weak self] in self?.messageEditingClosed() }
        detail.showNothing()
        staging.onChange = { [weak self] in self?.filesDidChange() }
        diff.onClose = { [weak self] in self?.showGraph() }
        diff.onWrapsLinesChange = { [weak self] in self?.context.settings.wrapsLines = $0 }
        stackedDiff.bar.toggles.onChange = { [weak self] _, isOn in self?.context.settings.wrapsLines = isOn }
        diff.onStepFile = { [weak self] offset in self?.detail.files.list?.moveSelection(by: offset) }
        stackedDiff.onClose = { [weak self] in self?.showGraph() }
        diff.onFilesMoved = { [weak self] moved in self?.filesMoved(moved) }
        stackedDiff.onFilesMoved = { [weak self] moved in self?.filesMoved(moved) }
        fileHistory.selectedFiles = { [weak self] in self?.detail.files.selectedFiles ?? [] }
        fileHistory.onShowInGraph = { [weak self] commit in self?.onShowInGraph?(commit) }
        wireConflicts()
        operationBanner.delegate = self
        fetch.delegate = self
        pull.delegate = self
        push.delegate = self
        checkout.delegate = self
        checkout.upstreamUpdate.delegate = self
        fastForward.delegate = self
        createBranch.delegate = self
        createWorktree.delegate = self
        mergeBranch.delegate = self
        renameBranch.delegate = self
        setBranchUpstream.delegate = self
        deleteBranch.delegate = self
        interactiveRebase.delegate = self
        cherryPick.delegate = self
        revertCommit.delegate = self
        reset.delegate = self
        savePatch.delegate = self
        squash.delegate = self
        rebaseOnto.delegate = self
        inlineReword.delegate = self
        staging.delegate = self
        createTag.delegate = self
        syncTag.delegate = self
        deleteTag.delegate = self
        createStash.delegate = self
        applyStash.delegate = self
        dropStash.delegate = self
        branchFromStash.delegate = self
        editRemote.delegate = self
        removeRemote.delegate = self
        lockWorktree.delegate = self
        removeWorktree.delegate = self
        undo.history.delegate = self
    }

    /// Hands the views the settings they follow.
    private func applySettings() {
        detail.files.layout = context.settings.fileListLayout
        diff.wrapping = context.settings.wrapsLines ? .view : .none
        stackedDiff.wrapsLines = context.settings.wrapsLines
    }
}

// MARK: - Pull requests

extension RepositoryViewController {
    /// The pull requests of the branches at `commit`, local and remote, each once.
    func pullRequests(at commit: ObjectName) -> [PullRequest] {
        var seen: Set<URL> = []
        return (viewModel.state.snapshot.refsByCommit[commit] ?? []).compactMap(viewModel.state.pullRequest(for:)).filter { seen.insert($0.url).inserted }
    }
}

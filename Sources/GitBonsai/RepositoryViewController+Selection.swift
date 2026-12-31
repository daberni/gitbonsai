import GitBonsaiCore
import AppKit
import GitEngine

/// How the history selection reaches the detail panel, the diff and the commit form.
extension RepositoryViewController {
    // MARK: Diff

    /// Opens files, chosen in the detail panel or elsewhere: one shows its diff or conflict view, several their diffs one below the other, none the graph again. `ready` runs once diffs are in place.
    func openFiles(_ files: [FileSelection], ready: (() -> Void)? = nil) {
        // The file under edit chosen again.
        if let editor = diff.editor, files == [editor.selection] { return }
        leaveEditor { [weak self] in
            guard let self else { return }
            detail.files.selectedFiles = files
            guard let first = files.first else { return showGraph() }
            if files.count == 1 && isConflict(first) { return showConflict(first.path) }
            conflicts.close()
            diff.show(files) { [weak self] in
                guard let self else { return }
                historyPane.show(diff.view)
                ready?()
            }
        }
    }

    /// The index or the working tree changed: the open diffs read their files again.
    func reloadDiffs() {
        if historyPane.current === conflicts.view { conflicts.reload() } else { diff.reload() }
    }

    /// The file list's selection follows the files the open diff now shows.
    func filesMoved(_ moved: [FileSelection: FileSelection]) {
        detail.files.selectedFiles = detail.files.selectedFiles.map { moved[$0] ?? $0 }
    }

    /// The graph comes back with the focus in the history, to go on through the commits: the file list keeps the focus only while a diff shows its selection.
    func showGraph() {
        leaveEditor { [weak self] in
            guard let self else { return }
            diff.close()
            conflicts.close()
            historyPane.show(history.view)
            detail.files.selectedFiles = []
            view.window?.makeFirstResponder(history.tableView)
        }
    }

    /// Navigation closes an open diff. The focus goes to the history when it was in the diff or in the file list that opened it, which the new selection replaces;
    /// elsewhere, such as in the search field, it stays, so typing goes on.
    private func closeDiff() {
        diff.close()
        conflicts.close()
        let open = historyPane.current
        guard open === diff.view || open === conflicts.view, let open else { return }
        let focus = view.window?.firstResponder as? NSView
        let focusFollows = focus.map { $0.isDescendant(of: open) || $0.isDescendant(of: detail) } ?? true
        historyPane.show(history.view)
        if focusFollows { view.window?.makeFirstResponder(history.tableView) }
    }

    /// Selects the stash in the history, so the detail panel lists its files, and opens the first one's diff, unless the selection moved on while its files were read.
    func showStash(_ stash: StashEntry) {
        history.navigate(to: stash.commitID)
        guard let row = viewModel.state.history.rowIndex(of: stash.commitID) else { return }
        let commit = viewModel.state.history.commits[row]
        Task {
            guard let file = try? await viewModel.state.repository.changedFiles(of: commit).first, shownSelection == [commit.id] else { return }
            openFiles([FileSelection(path: file.path, originalPath: file.originalPath, source: .commit(commit))])
        }
    }

    /// Selects the working directory row, where conflicts left by a stash show.
    func showWorkingDirectory() {
        guard let row = viewModel.state.history.kinds.firstIndex(of: .wip) else { return }
        history.select(row: row, scroll: true)
    }

    /// A rebase, cherry-pick, revert or merge is over: the history shows HEAD, and no file or diff of the conflict state stays open.
    /// A rewrite reads the log again, so HEAD may not be a row yet; the selection then waits for the reload.
    func operationEnded() {
        // The operation moved HEAD on purpose; even an unchanged selection now shows another state.
        shownSelection = nil
        selectionChanged(to: history.selectedRows)
        selectsHeadAfterLoad = true
        selectHeadIfLoaded()
    }

    func selectHeadIfLoaded() {
        guard selectsHeadAfterLoad, !viewModel.loader.isLoading, let row = viewModel.state.headSHA.flatMap({ viewModel.state.history.rowIndex(of: $0) }) else { return }
        selectsHeadAfterLoad = false
        history.select(row: row, scroll: true)
    }

    func showsCommitForm(at row: Int?) -> Bool {
        guard let row, viewModel.state.history.kinds.indices.contains(row) else { return false }
        let isHead = viewModel.state.history.commits[row].id == viewModel.state.headSHA
        // Amending with nothing changed shows the form under HEAD, as at an edit stop.
        return viewModel.state.history.kinds[row] == .wip || isHead && (viewModel.state.operationProgress?.isEditStop == true || commitFormController.view.isAmend)
    }

    /// The one rule for every way the history selection moves: a click or arrow key, ⌘- or ⇧-click, the parent link, the sidebar, tags and stashes, the search,
    /// a checkout or worktree switch, a commit that left the history, the end of a rebase. Another set of selected commits than the one shown closes an open diff and shows the new selection.
    /// The same commits again, as after staging, leave diff and panel as they are; changes of the working directory reach the panel through `metadataChanged`.
    /// The table clears its selection for a moment while it is rebuilt; that is no change either.
    func selectionChanged(to rows: IndexSet) {
        guard !rows.isEmpty, let last = rows.last, last < viewModel.state.history.commits.count else { return }
        let ids = rows.map { viewModel.state.history.commits[$0].id }
        guard ids != shownSelection else { return }
        guard diff.editor?.hasUnsavedEdits != true else {
            return leaveEditor { [weak self] in
                guard let self else { return }
                selectionChanged(to: history.selectedRows)
            }
        }
        shownSelection = ids
        closeDiff()
        comparison?.cancel()
        comparison = nil
        if rows.count == 1 {
            showDetail(for: last)
        } else {
            showComparison(of: rows)
        }
    }

    /// The working directory with one commit compares that commit with the working tree.
    private func showComparison(of rows: IndexSet) {
        detail.files.selectedFiles = []
        rightColumn.showsBar = false
        let wipRow = viewModel.state.history.kinds.firstIndex(of: .wip)
        let commits = rows.filter { $0 != wipRow }.map { viewModel.state.history.commits[$0] }
        let workingTreeBase = wipRow.flatMap { rows.contains($0) } == true && commits.count == 1 ? commits.first : nil
        let panel = detail.showComparison(of: commits, workingTreeBase: workingTreeBase, worktree: viewModel.state.worktree)
        panel.onFilesReplaced = { [weak self] models in self?.moveOpenFiles(to: models) }
        comparison = panel
    }

    /// The files are compared with another base: an open diff moves to the same file there, or closes when it is not listed.
    func moveOpenFiles(to models: [FileRowView.Model]) {
        guard !detail.files.selectedFiles.isEmpty else { return }
        var moved: [FileSelection: FileSelection] = [:]
        for open in detail.files.selectedFiles { moved[open] = models.first { $0.selection.path == open.path }?.selection }
        let matches = detail.files.selectedFiles.compactMap { moved[$0] }
        diff.model.keepSettings(in: moved)
        detail.files.selectedFiles = matches
        if matches.isEmpty { closeDiff() } else { openFiles(matches) }
    }

    /// The diff benchmarks launch the app with `-opensChangedFiles YES`: no one is there to select the files.
    private func openChangedFilesOnRequest(_ status: RepositoryStatus) {
        guard opensChangedFiles, !status.unstaged.isEmpty else { return }
        opensChangedFiles = false
        openFiles(status.unstaged.map { FileSelection(path: $0.path, originalPath: nil, source: .unstaged) })
    }

    /// A new selection in the history starts without a chosen file; a redraw of the same one keeps it.
    func showDetail(for row: Int?, keepingFile: Bool = false) {
        if !keepingFile { detail.files.selectedFiles = [] }
        rightColumn.showsBar = showsCommitForm(at: row)
        guard let row else { detail.showNothing(); return }
        if viewModel.state.history.kinds[row] == .wip, let status = viewModel.state.status {
            detail.showWorkingDirectory(status: status)
            openChangedFilesOnRequest(status)
        } else {
            detail.show(commit: viewModel.state.history.commits[row], strand: Theme.strand(viewModel.state.history.rows[row].color), isStash: viewModel.state.history.kinds[row] == .stash)
        }
    }
}

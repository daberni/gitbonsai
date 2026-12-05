import AppKit
import GitEngine

/// How the history selection reaches the detail panel, the diff and the commit form.
extension RepositoryViewController {
    // MARK: Diff

    /// Opens files as if they were chosen in the detail panel.
    func openFile(_ selection: FileSelection) {
        openFiles([selection])
    }

    func openFiles(_ files: [FileSelection]) {
        detail.files.selectedFiles = files
        showDiff(files)
    }

    /// One file shows its diff or conflict view, several their diffs stacked, none the graph again.
    func showDiff(_ files: [FileSelection]) {
        guard let first = files.first else { return showGraph() }
        if files.count == 1 && isConflict(first) { return showConflict(first.path) }
        conflicts.close()
        if files.count == 1 {
            stackedDiff.close()
            diff.show(first) { [weak self] in
                guard let self else { return }
                historyPane.show(diff.view)
            }
        } else {
            diff.close()
            stackedDiff.show(files) { [weak self] in
                guard let self else { return }
                historyPane.show(stackedDiff.view)
            }
        }
    }

    /// The index or the working tree changed: the open diffs read their files again.
    func reloadDiffs() {
        if historyPane.current === stackedDiff.view { stackedDiff.reload() } else { diff.reload() }
    }

    /// The diff's close button or Escape: the graph comes back with the focus. A diff that closes because its files were staged from the file list leaves the focus there, so the next key still reaches the list.
    func showGraph() {
        let focus = view.window?.firstResponder as? NSView
        let keepsFocus = focus.map { $0.isDescendant(of: detail) } ?? false
        diff.close()
        stackedDiff.close()
        conflicts.close()
        historyPane.show(history.view)
        detail.files.selectedFiles = []
        if !keepsFocus { view.window?.makeFirstResponder(history.tableView) }
    }

    /// Navigation closes an open diff. The focus goes to the history when it was in the diff or in the file list that opened it, which the new selection replaces;
    /// elsewhere, such as in the search field, it stays, so typing goes on.
    private func closeDiff() {
        diff.close()
        stackedDiff.close()
        conflicts.close()
        let open = historyPane.current
        guard open === diff.view || open === stackedDiff.view || open === conflicts.view, let open else { return }
        let focus = view.window?.firstResponder as? NSView
        let focusFollows = focus.map { $0.isDescendant(of: open) || $0.isDescendant(of: detail) } ?? true
        historyPane.show(history.view)
        if focusFollows { view.window?.makeFirstResponder(history.tableView) }
    }

    /// Selects the stash in the history, so the detail panel lists its files, and opens the first one's diff, unless the selection moved on while its files were read.
    func showStash(_ stash: StashEntry) {
        history.navigate(to: stash.commitID)
        guard let row = viewModel.history.rowIndex(of: stash.commitID) else { return }
        let commit = viewModel.history.commits[row]
        Task {
            guard let file = try? await viewModel.repository.changedFiles(of: commit).first, shownSelection == [commit.id] else { return }
            openFile(FileSelection(path: file.path, originalPath: file.originalPath, source: .commit(commit)))
        }
    }

    /// Selects the working directory row, where conflicts left by a stash show.
    func showWorkingDirectory() {
        guard let row = viewModel.history.kinds.firstIndex(of: .wip) else { return }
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
        guard selectsHeadAfterLoad, !viewModel.isLoading, let row = viewModel.headSHA.flatMap({ viewModel.history.rowIndex(of: $0) }) else { return }
        selectsHeadAfterLoad = false
        history.select(row: row, scroll: true)
    }

    func showsCommitForm(at row: Int?) -> Bool {
        guard let row, viewModel.history.kinds.indices.contains(row) else { return false }
        let isHead = viewModel.history.commits[row].id == viewModel.headSHA
        // Amending with nothing changed shows the form under HEAD, as at an edit stop.
        return viewModel.history.kinds[row] == .wip || isHead && (operationBanner.isEditStop || commitUseCase.form.isAmend)
    }

    /// The one rule for every way the history selection moves: a click or arrow key, ⌘- or ⇧-click, the parent link, the sidebar, tags and stashes, the search,
    /// a checkout or worktree switch, a commit that left the history, the end of a rebase. Another set of selected commits than the one shown closes an open diff and shows the new selection.
    /// The same commits again, as after staging, leave diff and panel as they are; changes of the working directory reach the panel through `metadataChanged`.
    /// The table clears its selection for a moment while it is rebuilt; that is no change either.
    func selectionChanged(to rows: IndexSet) {
        guard !rows.isEmpty, let last = rows.last, last < viewModel.history.commits.count else { return }
        let ids = rows.map { viewModel.history.commits[$0].id }
        guard ids != shownSelection else { return }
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

    /// The selected row while exactly one is selected.
    var singleSelectedRow: Int? {
        history.selectedRows.count == 1 ? history.selectedRows.first : nil
    }

    /// The base switch replaces the files; an open diff moves to the same file in the new comparison, or closes when it is not part of it.
    /// The working directory with one commit compares that commit with the working tree.
    func showComparison(of rows: IndexSet) {
        detail.files.selectedFiles = []
        rightColumn.showsBar = false
        let wipRow = viewModel.history.kinds.firstIndex(of: .wip)
        let commits = rows.filter { $0 != wipRow }.map { viewModel.history.commits[$0] }
        let workingTreeBase = wipRow.flatMap { rows.contains($0) } == true && commits.count == 1 ? commits.first : nil
        let panel = detail.showComparison(of: commits, workingTreeBase: workingTreeBase, worktree: viewModel.worktree)
        panel.onFilesReplaced = { [weak self] models in
            guard let self, !detail.files.selectedFiles.isEmpty else { return }
            let matches = detail.files.selectedFiles.compactMap { open in models.first { $0.selection.path == open.path }?.selection }
            detail.files.selectedFiles = matches
            if matches.isEmpty { closeDiff() } else { showDiff(matches) }
        }
        comparison = panel
    }

    /// A new selection in the history starts without a chosen file; a redraw of the same one keeps it.
    func showDetail(for row: Int?, keepingFile: Bool = false) {
        if !keepingFile { detail.files.selectedFiles = [] }
        rightColumn.showsBar = showsCommitForm(at: row)
        guard let row else { detail.showNothing(); return }
        if viewModel.history.kinds[row] == .wip, let status = viewModel.status {
            detail.showWorkingDirectory(status: status)
        } else {
            detail.show(commit: viewModel.history.commits[row], strand: Theme.strand(viewModel.history.rows[row].color), isStash: viewModel.history.kinds[row] == .stash)
        }
    }

    /// Selects the working directory together with `commit`, which shows their comparison.
    func compareWithWorkingDirectory(_ commit: Commit) {
        guard let wipRow = viewModel.history.kinds.firstIndex(of: .wip), let row = viewModel.history.rowIndex(of: commit.id) else { return NSSound.beep() }
        history.select(rows: [wipRow, row], scrollTo: row)
    }
}

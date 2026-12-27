import GitBonsaiCore
import AppKit
import GitEngine

/// Reads the diff or the whole file of the shown selection and lays out its lines.
extension DiffViewController {
    // MARK: Loading

    /// Shows the file once its diff is read, so the previous diff never flashes up; `ready` runs once it is in place. Standalone only: a stack hands its parts their reads.
    func show(_ selection: FileSelection, ready: (() -> Void)? = nil) {
        if let ready { readyActions.append(ready) }
        model.onEvent = { [weak self] event in self?.handle(event) }
        model.show([selection])
    }

    /// After the index changed: the file is read again, and the diff closes once it has no changes left.
    func reload() {
        model.reload()
    }

    /// The history moved on: a diff still loading must not appear, and a later reload has nothing to read again.
    func close() {
        model.close()
        clear()
    }

    /// The stack or the conflict view shows instead; the model goes on with their files.
    func clear() {
        readyActions = []
        selection = nil
    }

    /// The tab shows another worktree: the diff closes and the next reads go to the new one.
    func use(_ newModel: DiffViewModel) {
        close()
        model = newModel
    }

    func switchMode(to newMode: DiffMode) {
        guard let selection else { return }
        if blame.isOn {
            blame.isOn = false
            model.cancelBlame()
            if newMode == mode { return model.retry() }
        }
        model.setMode(newMode, of: selection)
    }

    func changeOptions(to newOptions: DiffOptions) {
        guard let selection else { return }
        model.setOptions(newOptions, of: selection)
        if newOptions.ignoresWhitespace == style.options.ignoresWhitespace { redraw(options: newOptions) }
    }

    func retry() {
        model.retry()
    }

    /// The model's events while one file shows; a stack routes them to its parts.
    private func handle(_ event: DiffViewModel.Event) {
        switch event {
        case .read(let update):
            // A file without changes left stays on screen until the file list, updated with the same status, chooses what follows it.
            if !update.gone.isEmpty { return }
            guard let (file, result) = update.results.first else { return }
            apply(result, of: file, scroll: update.scrolls[file] ?? .keep)
            if !update.moved.isEmpty { onFilesMoved?(update.moved) }
            let ready = readyActions
            readyActions = []
            ready.forEach { $0() }
        case .syntax(let selection, let syntax):
            applySyntax(syntax, of: selection)
        case .blame(let selection, let result):
            applyBlame(result, of: selection)
        }
    }

    func applySyntax(_ syntax: DiffSyntax, of selection: FileSelection) {
        guard self.selection == selection else { return }
        style.syntax = syntax
        hunks.recolour()
    }

    /// Shows what the model read for the file.
    func apply(_ result: Result<DiffViewModel.Read, Error>, of selection: FileSelection, scroll: DiffViewModel.Scroll) {
        let settings = model.settings(of: selection)
        mode = settings.mode
        style.options = settings.options
        imageMode = settings.imageMode
        self.selection = selection
        switch result {
        case .success(let read):
            images = read.images.flatMap { sides in read.diff.flatMap { ImageDiffLoader.content(of: sides, diff: $0) } }
            apply(read.diff, full: read.full, encoding: read.encoding, onlyLeftOut: read.onlyLeftOut, scrolling: scroll)
        case .failure(let error):
            images = nil
            apply(nil, full: nil, encoding: nil, onlyLeftOut: false, scrolling: scroll, failure: Self.message(of: error))
        }
    }

    static func message(of error: any Error) -> String {
        guard let gitError = error as? GitError else { return error.localizedDescription }
        return gitError.details ?? gitError.localizedDescription
    }

    static func failureContent(_ message: String, title: String = String(localized: "diff.failed.title", defaultValue: "The diff could not be read", bundle: .module)) -> EmptyStateView.Content {
        let retry = EmptyStateView.Content.Action(title: String(localized: "diff.failed.retry", defaultValue: "Retry", bundle: .module, comment: "Button below a diff that could not be read"), identifier: "diff.retry")
        return EmptyStateView.Content(title: title, detail: [message], detailIsCode: true, toolTip: message, action: retry)
    }

    /// The options changed only how lines are drawn.
    private func redraw(options: DiffOptions) {
        style.options = options
        switch pane {
        case .hunks: reloadHunks(force: true)
        case .file: showWholeFile()
        case .images, .empty: break
        }
    }

    private func apply(_ diff: FileDiff?, full: FileDiff?, encoding: WideTextEncoding?, onlyLeftOut: Bool, scrolling: DiffViewModel.Scroll, failure: String? = nil) {
        guard let selection else { return }
        self.diff = diff
        let lines = full?.hunks.flatMap(\.lines) ?? []
        // Lines read anew may stand elsewhere than those blamed before.
        if gapsSelection != selection || lines != fileLines || blame.failure != nil { blame.clear() }
        fileLines = lines
        // The lines shown around the hunks stay while the same file is read again with the same hunks; another file with equal hunks starts afresh.
        let fresh = DiffGaps(hunks: diff?.hunks ?? [])
        if gapsSelection != selection {
            wholeFileRead?.cancel()
            wholeFileRead = nil
        }
        gaps = gapsSelection == selection ? fresh.keepingExpansion(of: gaps) : fresh
        gapsSelection = selection
        if gaps.needsFileLines, !fileLines.isEmpty { gaps.attach(fileLines: fileLines) }
        header.show(selection, diff: diff, mode: mode, options: style.options, blames: showsBlame)
        style.prepare(diff: diff, fileLines: fileLines)
        showContent(insteadOfLines: failure.map { Self.failureContent($0) } ?? (onlyLeftOut ? Self.leftOutContent : Self.emptyContent(for: diff, encoding: encoding)), scrolling: scrolling)
    }

    /// Fills the pane the read and the modes ask for: the images of a changed image, else `empty` when there are no lines, else the whole file or the hunks.
    func showContent(insteadOfLines empty: EmptyStateView.Content?, scrolling: DiffViewModel.Scroll) {
        guard let selection else { return }
        pane = applyImages() ? .images : empty != nil ? .empty : mode == .file && !fileLines.isEmpty ? .file : .hunks
        if let empty { emptyState.show(empty) }
        hunkStarts = []
        if case .start = scrolling { hunks.currentHunk = nil }
        if pane == .file { showWholeFile() }
        if pane == .hunks, let diff {
            reloadHunks(force: false)
            // The lines show plain until both versions are parsed.
            model.highlight(diff, context: gaps.shownLines, of: selection)
        } else {
            hunks.reload(notices: [], lines: [], gaps: [], force: false)
            model.cancelHighlight(of: selection)
        }
        if showsBlame, blame.isMissing { model.blame(selection) }
        fitEmbeddedHeight()
        showOverview()
        // The whole file opens where its first change is.
        if case .start(let sideways) = scrolling {
            if pane == .file { fileViewer.scrollToTop(line: hunkStarts.first ?? 0, resettingSideways: sideways) } else { scrollToTop(hunk: nil, resettingSideways: sideways) }
        }
    }

    /// Above the lines, about the file as a whole.
    var notices: [String] {
        var notices = [imageNotice, style.notice, blame.failure.map { String(localized: "diff.notice.blameFailed", defaultValue: "Blame could not be read: \($0)", bundle: .module, comment: "Above the whole file; the argument is git's message") }].compactMap { $0 }
        if case .commit(_, .automaticMerge) = selection?.source { notices.append(String(localized: "diff.notice.automaticMerge", defaultValue: "Removed lines, markers included, are git’s merge.", bundle: .module, comment: "Above the diff of a merge commit against git's automatic merge; one short line, as the pane can be narrow. Markers are git's conflict markers")) }
        return notices
    }

    func linesRewrapped() {
        fitEmbeddedHeight()
        showOverview()
    }

    /// The marks beside the lines shown, in the coordinates of their documents.
    private func showOverview() {
        var hunkMarks = OverviewMarks()
        if pane == .hunks, let diff {
            if diff.isNew || diff.isDeleted {
                // One mark over everything: beside its lines alone, the hunk header above them would look like an unchanged start.
                hunkMarks.add(diff.isNew ? .added : .removed, minY: 0, height: hunks.contentHeight)
            } else {
                for (index, hunk) in diff.hunks.enumerated() {
                    hunkMarks.add(hunk.lines, from: gaps.leadingCount(ofHunk: index), of: hunks.linePositions(ofHunk: index), at: hunks.linesOffset(ofHunk: index))
                }
            }
        }
        hunksOverview.marks = hunkMarks
        var fileMarks = OverviewMarks()
        if pane == .file, !showsBlame { fileMarks.add(fileLines, from: 0, of: fileViewer.linePositions, at: 0) }
        fileOverview.marks = fileMarks
    }

    /// The file changed only in whitespace, which its options leave out.
    private static var leftOutContent: EmptyStateView.Content {
        EmptyStateView.Content(title: String(localized: "diff.empty.onlyWhitespace", defaultValue: "Only whitespace changed", bundle: .module), detail: [String(localized: "diff.empty.leftOutHint", defaultValue: "Ignore whitespace hides these changes.", bundle: .module, comment: "Below 'Only whitespace changed'; names the toggle in the diff's header")])
    }

    /// What to say instead of lines, or nil when the diff has lines to show. A rename or mode change without content change says so rather than "no changes".
    static func emptyContent(for diff: FileDiff?, encoding: WideTextEncoding?) -> EmptyStateView.Content? {
        guard let diff else { return EmptyStateView.Content(title: String(localized: "diff.empty.noChanges", defaultValue: "No changes", bundle: .module)) }
        if diff.isBinary, let encoding {
            let attribute = "\(diff.path) working-tree-encoding=\(encoding.workingTreeEncoding)"
            let detail = [
                String(localized: "diff.binary.info", defaultValue: "git treats this file as binary and shows no text comparison.", bundle: .module, comment: "Detail for a UTF-16 text file in the diff"),
                String(localized: "diff.binary.hint", defaultValue: "To compare it as text, add this line to .gitattributes:", bundle: .module, comment: "Followed by a .gitattributes line with working-tree-encoding"),
                attribute,
            ]
            return EmptyStateView.Content(title: String(localized: "diff.binary.textTitle", defaultValue: "\(encoding.name) Text", bundle: .module, comment: "Title for a text file in a wide encoding git treats as binary, e.g. UTF-16 LE Text"), detail: detail, toolTip: attribute)
        }
        if diff.isBinary { return EmptyStateView.Content(title: String(localized: "diff.binary.title", defaultValue: "Binary File", bundle: .module), detail: [String(localized: "diff.binary.detail", defaultValue: "No text comparison possible", bundle: .module)]) }
        guard diff.hunks.isEmpty else { return nil }
        let modes = diff.modeChanged ? diff.oldMode.flatMap { old in diff.newMode.map { "\(old) → \($0)" } } : nil
        if let oldPath = diff.oldPath {
            let title = diff.isCopy ? String(localized: "diff.empty.copied", defaultValue: "Copied, content unchanged", bundle: .module) : String(localized: "diff.empty.renamed", defaultValue: "Renamed, content unchanged", bundle: .module)
            let detail = [oldPath, "→ \(diff.path)"] + (modes.map { [String(localized: "diff.fileMode", defaultValue: "File mode \($0)", bundle: .module, comment: "e.g. File mode 100644 → 100755")] } ?? [])
            return EmptyStateView.Content(title: title, detail: detail, detailIsCode: true, toolTip: "\(oldPath) → \(diff.path)")
        }
        if let modes { return EmptyStateView.Content(title: String(localized: "diff.empty.modeOnly", defaultValue: "Only the file mode changed", bundle: .module), detail: [modes], detailIsCode: true) }
        if diff.isNew { return EmptyStateView.Content(title: String(localized: "diff.empty.added", defaultValue: "Empty file added", bundle: .module)) }
        if diff.isDeleted { return EmptyStateView.Content(title: String(localized: "diff.empty.deleted", defaultValue: "Empty file deleted", bundle: .module)) }
        return EmptyStateView.Content(title: String(localized: "diff.empty.noChanges", defaultValue: "No changes", bundle: .module))
    }

    /// The lines of each shown hunk, with the unchanged lines shown around it.
    func shownLines(ofHunk hunk: Int) -> [DiffLine] {
        guard let diff, diff.hunks.indices.contains(hunk) else { return [] }
        return gaps.lines(ofHunk: hunk, diff.hunks[hunk].lines)
    }

    private func reloadHunks(force: Bool) {
        let lines = (diff?.hunks.indices ?? 0..<0).map { shownLines(ofHunk: $0).map(\.text) }
        hunks.reload(notices: notices, lines: lines, gaps: gaps.hidden, force: force)
    }

    /// Shows more of the unchanged lines before, between or after the hunks; the first time in a file it reads the whole file for them.
    func expandGap(_ gap: Int, _ direction: DiffGaps.Direction) {
        if gaps.needsFileLines {
            guard wholeFileRead == nil, let selection else { return }
            let before = gaps
            wholeFileRead = Task { [weak self] in
                guard let self else { return }
                let full = try? await model.wholeFile(of: selection, options: style.options)
                guard !Task.isCancelled else { return }
                wholeFileRead = nil
                // Another file or other hunks shown meanwhile take no lines from this read.
                guard self.selection == selection, gaps == before else { return }
                guard let full, gaps.attach(fileLines: full.hunks.flatMap(\.lines)) else {
                    // Without the file's lines the gaps cannot open; their rows leave instead of reading again on every click.
                    gaps.close()
                    reloadHunks(force: false)
                    fitEmbeddedHeight()
                    showOverview()
                    return
                }
                expandGap(gap, direction)
            }
            return
        }
        gaps.expand(gap, direction)
        reloadHunks(force: false)
        fitEmbeddedHeight()
        showOverview()
        if let selection, let diff { model.highlight(diff, context: gaps.shownLines, of: selection) }
    }
}

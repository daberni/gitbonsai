import GitBonsaiCore
import AppKit
import GitEngine

/// Reads the diff or the whole file of the shown selection and lays out its lines.
extension DiffViewController {
    // MARK: Loading

    /// Shows the file once its diff is read, so the previous diff never flashes up; `ready` runs once it is in place. Standalone only: a stack hands its parts their reads.
    func show(_ selection: FileSelection, ready: (() -> Void)? = nil) {
        if let ready { readyActions.append(ready) }
        model.show([selection])
    }

    /// After the index changed: the file is read again, and the diff closes once it has no changes left.
    func reload() {
        model.reload()
    }

    /// The history moved on: a diff still loading must not appear, and a later reload has nothing to read again.
    func close() {
        model.close()
        readyActions = []
        selection = nil
    }

    /// The tab shows another worktree: the diff closes and the next reads go to the new one.
    func use(_ newModel: DiffViewModel) {
        close()
        model.onEvent = nil
        model = newModel
        newModel.onEvent = { [weak self] event in self?.handle(event) }
    }

    func switchMode(to newMode: DiffMode) {
        model.setMode(newMode)
    }

    func changeOptions(to newOptions: DiffOptions) {
        model.setOptions(newOptions)
    }

    func retry() {
        model.retry()
    }

    /// The events of the standalone diff's own model; a stack routes its model's events to its parts.
    func handle(_ event: DiffViewModel.Event) {
        switch event {
        case .read(let update):
            // A file without changes left stays on screen until the file list, updated with the same status, chooses what follows it.
            if !update.gone.isEmpty { return }
            guard let (file, result) = update.results.first else { return }
            apply(result, of: file, scroll: update.scroll)
            if !update.moved.isEmpty { onFilesMoved?(update.moved) }
            let ready = readyActions
            readyActions = []
            ready.forEach { $0() }
        case .syntax(let selection, let syntax):
            applySyntax(syntax, of: selection)
        case .redraw(let options):
            redraw(options: options)
        }
    }

    func applySyntax(_ syntax: DiffSyntax, of selection: FileSelection) {
        guard self.selection == selection else { return }
        style.syntax = syntax
        hunks.recolour()
    }

    /// Shows what the model read for the file.
    func apply(_ result: Result<DiffViewModel.Read, Error>, of selection: FileSelection, scroll: DiffViewModel.Scroll) {
        mode = model.mode
        style.options = model.options
        self.selection = selection
        switch result {
        case .success(let read):
            images = read.images.flatMap { sides in read.diff.flatMap { ImageDiffLoader.content(of: sides, diff: $0) } }
            words = read.words
            apply(read.diff, full: read.full, encoding: read.encoding, onlyLeftOut: read.onlyLeftOut, scrolling: scroll)
        case .failure(let error):
            let message: String
            if let gitError = error as? GitError {
                message = gitError.details ?? gitError.localizedDescription
            } else {
                message = error.localizedDescription
            }
            images = nil
            words = nil
            apply(nil, full: nil, encoding: nil, onlyLeftOut: false, scrolling: scroll, failure: message)
        }
    }

    private static func failureContent(_ message: String) -> EmptyStateView.Content {
        let retry = EmptyStateView.Content.Action(title: String(localized: "diff.failed.retry", defaultValue: "Retry", bundle: .module, comment: "Button below a diff that could not be read"), identifier: "diff.retry")
        return EmptyStateView.Content(title: String(localized: "diff.failed.title", defaultValue: "The diff could not be read", bundle: .module), detail: [message], detailIsCode: true, toolTip: message, action: retry)
    }

    /// The options changed only how lines are drawn.
    func redraw(options: DiffOptions) {
        style.options = options
        hunks.reload(notices: hunks.notices, lineCounts: shownLineCounts, lines: shownTexts, force: true)
        if mode == .file, !fileViewer.isHidden, let diff { showWholeFile(diff, notice: fileNotice.text.isEmpty ? nil : fileNotice.text) }
    }

    private func apply(_ diff: FileDiff?, full: FileDiff?, encoding: WideTextEncoding?, onlyLeftOut: Bool, scrolling: DiffViewModel.Scroll, failure: String? = nil) {
        guard let selection else { return }
        self.diff = diff
        fileLines = full?.hunks.flatMap(\.lines) ?? []
        header.show(selection, diff: diff, mode: mode, options: style.options)
        style.prepare(diff: shown, fileLines: fileLines)
        var notices = imageNotice.map { [$0] } ?? []
        notices += style.notice.map { [$0] } ?? []
        hunkStarts = []
        let showsImages = applyImages()
        let empty = failure.map(Self.failureContent) ?? (showsImages ? nil : onlyLeftOut ? Self.leftOutContent(style.options.whitespace) : Self.emptyContent(for: diff, encoding: encoding))
        if let empty { emptyState.show(empty) }
        emptyState.isHidden = empty == nil
        scroll.isHidden = empty != nil || showsImages
        let showsFile = diff != nil && empty == nil && mode == .file && !fileLines.isEmpty
        fileViewer.isHidden = !showsFile
        fileNotice.isHidden = !showsFile
        if showsFile { scroll.isHidden = true }
        let showsHunks = !showsFile && empty == nil && shown != nil
        if showsFile, let diff {
            showWholeFile(diff, notice: notices.isEmpty ? nil : notices.joined(separator: " · "))
        }
        if case .start = scrolling { hunks.currentHunk = nil }
        hunks.reload(notices: showsHunks ? notices : [], lineCounts: showsHunks ? shownLineCounts : [], lines: showsHunks ? shownTexts : [], force: false)
        fitEmbeddedHeight()
        showOverview(hunks: showsHunks, file: showsFile)
        highlightHunks(selection: selection, show: !showsFile && empty == nil)
        // The whole file opens where its first change is.
        if case .start(let sideways) = scrolling {
            if showsFile { fileViewer.scrollToTop(line: hunkStarts.first ?? 0, resettingSideways: sideways) } else { scrollToTop(hunk: nil, resettingSideways: sideways) }
        }
    }

    /// The marks beside the lines shown, in the coordinates of their documents; each ruler shows only with its lines.
    private func showOverview(hunks showsHunks: Bool, file showsFile: Bool) {
        hunksOverview.isHidden = isEmbedded || scroll.isHidden
        fileOverview.isHidden = isEmbedded || !showsFile
        var hunkMarks = OverviewMarks()
        if showsHunks, let shown {
            for (index, hunk) in shown.hunks.enumerated() {
                hunkMarks.add(hunk.lines, at: hunks.offset(ofHunk: index) + Theme.Diff.hunkHeight, lineHeight: Theme.TextViewer.lineHeight)
            }
        }
        hunksOverview.marks = hunkMarks
        var fileMarks = OverviewMarks()
        if showsFile { fileMarks.add(fileLines, at: 0, lineHeight: Theme.TextViewer.lineHeight) }
        fileOverview.marks = fileMarks
    }

    /// Colours the hunks' lines once both versions are parsed; until then they show plain.
    private func highlightHunks(selection: FileSelection, show: Bool) {
        guard show, let shown else { return model.cancelHighlight(of: selection) }
        model.highlight(shown, of: selection)
    }

    /// The file changed only in whitespace or blank lines the options leave out.
    private static func leftOutContent(_ whitespace: DiffWhitespace) -> EmptyStateView.Content {
        let title = whitespace.ignoring == .nothing ? String(localized: "diff.empty.onlyBlankLines", defaultValue: "Only blank lines changed", bundle: .module) : String(localized: "diff.empty.onlyWhitespace", defaultValue: "Only whitespace changed", bundle: .module)
        return EmptyStateView.Content(title: title, detail: [String(localized: "diff.empty.leftOutHint", defaultValue: "The diff options hide these changes.", bundle: .module, comment: "Below 'Only whitespace changed' while Ignore Whitespace or Ignore blank Lines is on")])
    }

    /// What to say instead of lines, or nil when the diff has lines to show. A rename or mode change without content change says so rather than "no changes".
    private static func emptyContent(for diff: FileDiff?, encoding: WideTextEncoding?) -> EmptyStateView.Content? {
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

    /// The number of lines of each shown hunk.
    var shownLineCounts: [Int] { shown?.hunks.map(\.lines.count) ?? [] }
    var shownTexts: [String] { shown?.hunks.flatMap { $0.lines.map(\.text) } ?? [] }
}

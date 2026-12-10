import GitBonsaiCore
import AppKit
import GitEngine

/// Reads the diff or the whole file of the shown selection and lays out its lines.
extension DiffViewController {
    // MARK: Loading

    /// Reads the file's diff and only then replaces what is shown, so the previous diff never flashes up. `ready` runs once the new one is in place.
    /// Another file starts at the top left; the same file again keeps its place.
    func show(_ selection: FileSelection, ready: (() -> Void)? = nil) {
        let isNewFile = selection != (pending?.selection ?? self.selection)
        if isNewFile { loadsLargeImages = false }
        load(selection, scroll: isNewFile ? .start(sideways: true) : .keep, closesWhenGone: false, ready: ready)
    }

    /// The history moved on: a diff still loading must not appear, and a later reload has nothing to read again.
    func close() {
        model.cancel()
        pending = nil
        selection = nil
    }

    /// The tab shows another worktree: the diff closes and the next reads go to the new one.
    func use(_ newModel: DiffViewModel) {
        close()
        model.onEvent = nil
        model = newModel
        newModel.onEvent = { [weak self] event in self?.handle(event) }
    }

    /// After the index changed: the same file, read again. Once it has no changes left on the side shown, the diff closes; a read that failed keeps what is shown.
    func reload() {
        guard let selection = pending?.selection ?? selection else { return }
        load(selection, scroll: .keep, closesWhenGone: true)
    }

    /// The new mode holds for this file right away and for every file after it.
    func switchMode(to newMode: DiffMode) {
        guard newMode != mode, let selection = pending?.selection ?? selection else { return }
        mode = newMode
        preferences.mode = newMode
        load(selection, scroll: .start(sideways: false), closesWhenGone: false)
    }

    /// Every read goes through here. A load that replaces one still pending keeps what that one promised: its scroll reset, its `ready` and that it shows the file even without changes.
    func load(_ selection: FileSelection, scroll: PendingLoad.Scroll, closesWhenGone: Bool, ready: (() -> Void)? = nil) {
        let previous = pending?.selection == selection ? pending : nil
        pending = PendingLoad(selection: selection, scroll: max(scroll, previous?.scroll ?? .keep), closesWhenGone: previous.map { $0.closesWhenGone && closesWhenGone } ?? closesWhenGone, ready: (previous?.ready ?? []) + (ready.map { [$0] } ?? []))
        model.load(selection, mode: mode, options: style.options, loadingLargeImages: loadsLargeImages)
    }

    func handle(_ event: DiffViewModel.Event) {
        switch event {
        case .read(let selection, let result):
            guard let load = pending, load.selection == selection else { return }
            finish(load, result: result)
        case .syntax(let selection, let syntax):
            guard self.selection == selection else { return }
            style.syntax = syntax
            hunks.recolour()
        }
    }

    private func finish(_ load: PendingLoad, result: Result<DiffViewModel.Read, Error>) {
        let selection = load.selection
        pending = nil
        switch result {
        case .success(let read):
            // Only a diff that is gone closes the view.
            if load.closesWhenGone, read.diff == nil { onClose?(); return }
            self.selection = selection
            images = read.images.flatMap { sides in read.diff.flatMap { ImageDiffLoader.content(of: sides, diff: $0) } }
            words = read.words
            apply(read.diff, full: read.full, encoding: read.encoding, onlyLeftOut: read.onlyLeftOut, scrolling: load.scroll)
        case .failure(let error):
            let message: String
            if let gitError = error as? GitError {
                message = gitError.details ?? gitError.localizedDescription
            } else {
                message = error.localizedDescription
            }
            // A reload that fails, such as on a lock held for a moment, says nothing about the file and keeps what is shown.
            if load.closesWhenGone, self.selection == selection { return }
            self.selection = selection
            images = nil
            words = nil
            apply(nil, full: nil, encoding: nil, onlyLeftOut: false, scrolling: load.scroll, failure: message)
        }
        load.ready.forEach { $0() }
    }

    /// Reads the shown file again after a failed read.
    func retry() {
        guard let selection = pending?.selection ?? selection else { return }
        load(selection, scroll: .keep, closesWhenGone: false)
    }

    private static func failureContent(_ message: String) -> EmptyStateView.Content {
        let retry = EmptyStateView.Content.Action(title: String(localized: "diff.failed.retry", defaultValue: "Retry", bundle: .module, comment: "Button below a diff that could not be read"), identifier: "diff.retry")
        return EmptyStateView.Content(title: String(localized: "diff.failed.title", defaultValue: "The diff could not be read", bundle: .module), detail: [message], detailIsCode: true, toolTip: message, action: retry)
    }

    /// Invisibles change how the lines are drawn; word diff and whitespace read the file again.
    func changeOptions(to newOptions: DiffOptions) {
        guard newOptions != style.options else { return }
        let readsAgain = newOptions.readsDifferently(from: style.options)
        style.options = newOptions
        preferences.options = newOptions
        if readsAgain, let selection = pending?.selection ?? selection {
            load(selection, scroll: .keep, closesWhenGone: false)
            return
        }
        hunks.reload(notices: hunks.notices, lineCounts: shownLineCounts, lines: shownTexts, force: true)
        if mode == .file, !fileViewer.isHidden, let diff { showWholeFile(diff, notice: fileNotice.text.isEmpty ? nil : fileNotice.text) }
    }

    private func apply(_ diff: FileDiff?, full: FileDiff?, encoding: WideTextEncoding?, onlyLeftOut: Bool, scrolling: PendingLoad.Scroll, failure: String? = nil) {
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
        guard show, let shown else { return model.cancelHighlight() }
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

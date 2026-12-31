import GitBonsaiCore
import AppKit
import GitEngine

/// The diff of one or several files, shown in the history pane in place of the graph, or in the history window of a file. In the working directory each hunk can be staged or unstaged, and unstaged or untracked hunks discarded.
/// The files stand one below the other, each under its header. Over several a bar names their count and offers what fits every file; for too many files only the count shows.
@MainActor
final class DiffViewController: NSObject, CommandProvider {
    let view = DiffRootView()
    var onClose: (() -> Void)?
    /// A reload followed shown files to other selections, such as a new file to its unstaged changes after some of its lines were staged.
    var onFilesMoved: (([FileSelection: FileSelection]) -> Void)?
    /// `n` and `p` past the last or first file shown: the file list selects the next or previous one.
    var onStepFile: ((Int) -> Void)?
    /// The toggles changed a setting that every diff follows; it comes back through `wrapsLines` and `changeOptions`.
    var onWrapsLinesChange: ((Bool) -> Void)?
    var onOptionsChange: ((DiffOptions) -> Void)?
    /// Where long lines go on in a row below instead of off to the right.
    var wrapsLines = false {
        didSet {
            text.wrapsLines = wrapsLines
            editor?.wrapsLines = wrapsLines
            showOptions()
        }
    }
    /// The files shown, once they are read.
    private(set) var files: [DiffFile] = []
    /// Who last changed each line, beside the file as it is; only the history window turns it on.
    let blame = DiffBlame()
    let staging: StagingUseCase
    private(set) var model: DiffViewModel
    private let offersBlame: Bool
    /// Asks to edit the file shown alone; `show` puts the editor over its diff; nil in the history window, which only looks back.
    var onEdit: ((FileSelection) -> Void)?
    /// The file under edit; nil while the diff shows.
    private(set) var editor: FileEditor?
    let bar = StackedDiffBar()
    let text = DiffTextView()
    private let countState = EmptyStateView()
    private lazy var barLeading = bar.leadingAnchor.constraint(equalTo: view.leadingAnchor)
    private lazy var barTrailing = bar.trailingAnchor.constraint(equalTo: view.trailingAnchor)
    private lazy var barHeight = bar.heightAnchor.constraint(equalToConstant: 0)
    /// The diff spans the history column under the glass panels; its header, numbers, text and overview keep beside them, the line washes run underneath.
    var sideInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0) {
        didSet {
            barLeading.constant = sideInsets.leading
            barTrailing.constant = -sideInsets.trailing
            text.sideInsets = sideInsets
            countState.sideInsets = sideInsets
            editor?.sideInsets = sideInsets
        }
    }
    /// What the bar's actions apply to; also set while the files are too many to show.
    private var selections: [FileSelection] = []
    /// From choosing files until their diff draws.
    private var showing: Signposts.Interval?
    /// What runs once the files asked for by `show` are in place.
    private var readyActions: [() -> Void] = []

    /// The model reads the files and holds their settings.
    init(staging: StagingUseCase, model: DiffViewModel, offersBlame: Bool = false) {
        self.staging = staging
        self.model = model
        self.offersBlame = offersBlame
        super.init()

        view.onKey = { [weak self] key in self?.handleKey(key) ?? false }
        bar.onClose = { [weak self] in self?.onClose?() }
        bar.onAction = { [weak self] in self?.run($0) }
        bar.toggles.onChange = { [weak self] in self?.set($0, on: $1) }
        bar.hunkSteps.onStep = { [weak self] in self?.jumpToHunk(forward: $0) }
        bar.isHidden = true
        bar.trailingInset = text.overview.restingWidth
        text.delegate = self
        text.onOverviewWidthChange = { [bar, text] in bar.trailingInset = text.overview.restingWidth }
        countState.isHidden = true

        view.addConstrainedSubviews([text, countState, bar])
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.topAnchor),
            barLeading,
            barTrailing,
            barHeight,
        ])
        for content in [text, countState] as [NSView] {
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: bar.bottomAnchor),
                content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
        }
    }

    // MARK: Showing

    /// Shows the files once their diffs are read, so the previous diff never flashes up and none shows half filled; `ready` runs once they are in place.
    func show(_ selections: [FileSelection], ready: (() -> Void)? = nil) {
        closeEditor()
        if let ready { readyActions.append(ready) }
        guard selections.count <= Theme.Diff.maximumStacked else { return showCount(of: selections) }
        showing?.end("replaced")
        showing = Signposts.begin("diff.show", "\(selections.count) files")
        model.onEvent = { [weak self] event in self?.handle(event) }
        model.show(selections)
    }

    /// After the index or the working tree changed: files without changes left leave the diff, but not from under their editor.
    func reload() {
        guard let editor else { return model.reload() }
        model.retry()
        editor.reload()
    }

    /// The history moved on: a diff still loading must not appear, and a later reload has nothing to read again.
    func close() {
        model.close()
        clear()
    }

    /// The conflict view shows instead; the model goes on with its file.
    func clear() {
        closeEditor()
        readyActions = []
        files = []
        showing?.end("closed")
        showing = nil
    }

    /// The tab shows another worktree: the diff closes and the next reads go to the new one.
    func use(_ newModel: DiffViewModel) {
        close()
        model = newModel
    }

    private func showCount(of selections: [FileSelection]) {
        model.select(selections)
        files = []
        text.show([], scroll: .start(sideways: true))
        countState.show(EmptyStateView.Content(title: String(localized: "diff.stack.count", defaultValue: "\(selections.count) files selected", bundle: .module), detail: [String(localized: "diff.stack.tooMany", defaultValue: "Too many to show their diffs one below the other", bundle: .module)]))
        countState.isHidden = false
        showBar(for: selections)
        runReadyActions()
    }

    private func showBar(for selections: [FileSelection]) {
        self.selections = selections
        bar.isHidden = selections.count < 2
        barHeight.constant = bar.isHidden ? 0 : Theme.Diff.headerHeight
        bar.show(count: selections.count, actions: sharedActions, showsDiffs: !files.isEmpty, stepsHunks: text.text.hunks.count > 1)
    }

    private func showOptions() {
        bar.toggles.show(model.options, wrapsLines: wrapsLines)
        text.configureFileHeaders()
    }

    private func runReadyActions() {
        let ready = readyActions
        readyActions = []
        ready.forEach { $0() }
    }

    // MARK: Following the model

    private func handle(_ event: DiffViewModel.Event) {
        switch event {
        case .read(let update):
            show(update)
        case .syntax(let selection, let syntax):
            guard let file = file(selection) else { return }
            if file.take(syntax) { show() } else { text.recolour(file) }
        case .blame(let selection, let result):
            guard let file = file(selection), file.showsBlame else { return }
            show(scroll: file.takeBlame(result) && blame.failure == nil ? .start(sideways: true) : .keep)
        }
    }

    private func file(_ selection: FileSelection) -> DiffFile? { files.first { $0.selection == selection } }

    private func show(_ update: DiffViewModel.Update) {
        // Files that all have no changes left stay on screen until the file list, updated with the same status, chooses what follows them.
        guard !model.files.isEmpty else { return }
        var known = Dictionary(uniqueKeysWithValues: files.map { ($0.selection, $0) })
        for (old, new) in update.moved { known[new] = known.removeValue(forKey: old) }
        files = model.files.map { selection in
            let file = known[selection] ?? DiffFile(selection, blame: blame)
            if let result = update.results[selection] {
                model.cancelHighlight(of: selection)
                file.take(result, of: selection, settings: model.settings(of: selection), options: model.options)
            }
            return file
        }
        if let file = files.first { editor?.follow(file.selection, diff: file.diff) }
        countState.isHidden = true
        let started = files.filter { if case .start = update.scrolls[$0.selection] { true } else { false } }
        show(scroll: started.count == files.count ? update.scrolls.values.max() ?? .keep : .keep, restarted: started)
        for file in files where file.showsBlame && blame.isMissing { model.blame(file.selection) }
        if !update.moved.isEmpty { onFilesMoved?(update.moved) }
        runReadyActions()
        if let showing { text.viewer.backdrop.endOnDraw(showing) }
        showing = nil
    }

    /// Lays out what the files show now.
    private func show(scroll: DiffViewModel.Scroll = .keep, restarted: [DiffFile] = []) {
        text.show(files, scroll: scroll, restarted: restarted)
        showBar(for: files.map(\.selection))
        bar.toggles.show(model.options, wrapsLines: wrapsLines)
    }

    // MARK: How a file shows

    func switchMode(to mode: DiffMode, of file: DiffFile) {
        if blame.isOn {
            blame.isOn = false
            model.cancelBlame()
            if mode == file.mode { return model.retry() }
        }
        model.setMode(mode, of: file.selection)
    }

    private func set(_ toggle: DiffToggles.Toggle, on isOn: Bool) {
        var options = model.options
        switch toggle {
        case .invisibles: options.showsInvisibles = isOn
        case .whitespace: options.ignoresWhitespace = isOn
        case .wrapping:
            onWrapsLinesChange?(isOn)
            return
        }
        onOptionsChange?(options)
    }

    func changeOptions(to options: DiffOptions) {
        let old = model.options
        model.setOptions(options)
        // Files read with other whitespace draw with the new options once they are read again.
        guard options != old, options.ignoresWhitespace == old.ignoresWhitespace, !files.isEmpty else { return }
        for file in files { file.draw(with: options) }
        show()
    }

    func switchImageMode(to mode: ImageDiffMode, of file: DiffFile) {
        model.setImageMode(mode, of: file.selection)
        file.compareImages(in: mode)
        show(restarted: [file])
    }

    /// The lines come from the read of the whole file, so they show before git has found who made them.
    private func showBlame(of file: DiffFile) {
        guard !blame.isOn else { return }
        blame.isOn = true
        if file.mode == .file { model.retry() } else { model.setMode(.file, of: file.selection, isChoice: false) }
    }

    /// Scrolls the blamed file to a line, with a few lines above it.
    func reveal(line number: Int) {
        guard text.text.showsBlame, let first = text.text.main.blocks.first?.lines.lowerBound else { return }
        text.viewer.scrollToTop(line: first + max(number - 1 - Theme.Blame.linesAbove, 0), resettingSideways: false)
    }

    // MARK: Editing

    /// Only text of the working directory, shown alone: what is staged or committed has no file to write.
    var offersEditing: Bool { onEdit != nil && files.count == 1 && files[0].selection.isStageable && files[0].diff?.hasText == true }

    func edit() {
        if let file = files.first { onEdit?(file.selection) }
    }

    /// The editor opens at the line the diff shows.
    func show(_ editor: FileEditor) {
        let place = text.editingPlace
        self.editor = editor
        editor.wrapsLines = wrapsLines
        editor.sideInsets = sideInsets
        editor.onWrapsLinesChange = { [weak self] in self?.onWrapsLinesChange?($0) }
        editor.onDone = { [weak self] in self?.endEditing() }
        // The diff's header would answer Esc in place of the editor's.
        text.isHidden = true
        view.addConstrainedSubviews([editor.view])
        editor.view.pinEdges(to: text)
        view.layoutSubtreeIfNeeded()
        editor.start(line: place.line, offset: place.offset)
    }

    /// Back to the diff without a question; what was typed since the last save is gone.
    private func closeEditor() {
        guard let editor else { return }
        editor.view.removeFromSuperview()
        self.editor = nil
        text.isHidden = false
        editor.onClosed?()
    }

    /// The diff shows again where it was, or gives way when the file has no changes left.
    private func endEditing() {
        guard editor != nil else { return }
        closeEditor()
        guard files.first?.diff != nil else { return onClose?() ?? () }
        view.window?.makeFirstResponder(text.viewer.textView)
    }

    // MARK: Actions on files

    private func stageOrUnstage(_ file: DiffFile) {
        guard file.diff != nil else { return }
        if file.selection.isUnstageable { staging.unstage([file.selection.path]) } else { staging.stage([file.selection.path]) }
    }

    /// What fits every file: working directory files that all have unstaged changes, or that are all staged.
    private var sharedActions: [StackedDiffBar.Action] {
        let state = staging.fileKeyState(for: selections)
        var actions: [StackedDiffBar.Action] = []
        if CommandRules.discardFiles(state) == nil { actions.append(.discard) }
        if CommandRules.stageFiles(state) == nil { actions.append(.stage) }
        if CommandRules.unstageFiles(state) == nil { actions.append(.unstage) }
        return actions
    }

    private func run(_ action: StackedDiffBar.Action) {
        let paths = selections.map(\.path)
        switch action {
        case .stage: staging.stage(paths)
        case .unstage: staging.unstage(paths)
        case .discard: staging.discard(selections)
        }
    }
}

// MARK: - The views in the text

extension DiffViewController: DiffTextViewDelegate {
    func configure(_ header: DiffHeaderView, for file: DiffFile) {
        header.show(file.selection, diff: file.diff, mode: file.mode, options: model.options, wrapsLines: wrapsLines, isAlone: files.count == 1, offersBlame: offersBlame, blames: file.showsBlame, offersEditing: offersEditing)
        header.offersClose = onClose != nil && files.count == 1
        let images = file.offeredImageModes
        header.showImageModes(images.shown, offered: images.offered)
        header.onClose = { [weak self] in self?.onClose?() }
        header.toggles.onChange = { [weak self] in self?.set($0, on: $1) }
        header.hunkSteps.onStep = { [weak self] in self?.jumpToHunk(forward: $0) }
        header.onModeChange = { [weak self] in self?.switchMode(to: $0, of: file) }
        header.onImageModeChange = { [weak self] in self?.switchImageMode(to: $0, of: file) }
        header.onBlame = { [weak self] in self?.showBlame(of: file) }
        header.onEdit = { [weak self] in self?.edit() }
        header.onFileAction = { [weak self] in self?.stageOrUnstage(file) }
    }

    func loadLargeImages(of file: DiffFile) {
        model.loadLargeImages(of: file.selection)
    }

    func retry() {
        model.retry()
    }

    /// The lines show plain until both versions of the file are parsed.
    func colour(_ file: DiffFile) {
        guard let diff = file.diff else { return }
        model.highlight(diff, context: file.contextLines, of: file.selection)
    }

    /// Shows more of the unchanged lines before, between or after the hunks; the first time in a file it reads the whole file for them.
    func expandGap(_ gap: Int, _ direction: DiffGaps.Direction, of file: DiffFile) {
        guard file.gaps.needsFileLines else {
            file.expandGap(gap, direction)
            return show()
        }
        guard file.wholeFileRead == nil else { return }
        let (selection, gaps) = (file.selection, file.gaps)
        file.wholeFileRead = Task { [weak self] in
            let full = try? await self?.model.wholeFile(of: selection)
            guard let self, !Task.isCancelled else { return }
            file.wholeFileRead = nil
            // Another file or other hunks shown meanwhile take no lines from this read.
            guard self.file(selection) === file, file.gaps == gaps else { return }
            file.attach(wholeFile: full)
            expandGap(gap, direction, of: file)
        }
    }
}

import GitBonsaiCore
import AppKit
import GitEngine
import TextViewerModel
import os

/// The diff of one file, shown in the history pane in place of the graph. In the working directory each hunk can be staged or unstaged, and unstaged or untracked hunks discarded.
/// The "Whole file" mode shows the whole file with the changes in place instead, in the shared `TextViewer`; hunks are staged in the "Diff" mode only.
/// Embedded in `StackedDiffController` it shows one of several files: as tall as its content, scrolled by the stack around it.
@MainActor
final class DiffViewController: NSObject, CommandProvider {
    let view = DiffRootView()
    var onClose: (() -> Void)?
    /// A reload followed shown files to other selections, such as a new file to its unstaged changes after some of its lines were staged.
    var onFilesMoved: (([FileSelection: FileSelection]) -> Void)?
    /// `n` and `p`: the file list selects the next or previous file.
    var onStepFile: ((Int) -> Void)?
    /// The header turned wrapping on or off; the setting comes back through `wrapping`.
    var onWrapsLinesChange: ((Bool) -> Void)?
    var selection: FileSelection?
    /// Where long lines go on in a row below instead of off to the right.
    var wrapping = TextViewer.Wrapping.none {
        didSet {
            guard wrapping != oldValue else { return }
            header.wrapsLines = wrapping != .none
            scroll.hasHorizontalScroller = wrapping == .none
            hunks.wrapping = wrapping
            fileViewer.wrapping = wrapping
            fitEmbeddedHeight()
        }
    }

    let staging: StagingUseCase
    var model: DiffViewModel
    let header = DiffHeaderView()
    /// The "Diff" mode: each hunk with its header and its selectable lines.
    let hunks = DiffHunkStack()
    let scroll: NSScrollView
    let isEmbedded: Bool
    /// Where the changes sit, beside the hunks and beside the whole file; a stacked file has none, the stack scrolls it.
    let hunksOverview = OverviewRuler()
    let fileOverview = OverviewRuler()
    private var headerLeading: NSLayoutConstraint!
    private var headerTrailing: NSLayoutConstraint!
    /// The diff spans the history column under the glass panels; its file header, numbers, text and overview keep beside them, the line washes run underneath.
    var sideInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0) {
        didSet {
            headerLeading.constant = sideInsets.leading
            headerTrailing.constant = -sideInsets.trailing
            hunks.sideInsets = sideInsets
            fileViewer.sideInsets = sideInsets
            fileNotice.leadingInset = sideInsets.leading
            emptyState.sideInsets = sideInsets
            imageView.sideInsets = sideInsets
            hunksOverview.trailingInset = sideInsets.trailing
            fileOverview.trailingInset = sideInsets.trailing
            scroll.scrollerInsets = NSEdgeInsets(top: 0, left: sideInsets.leading, bottom: 0, right: sideInsets.trailing)
        }
    }
    /// The embedded view's height, which follows its content.
    private var embeddedHeight: NSLayoutConstraint?
    /// What stands below the header: the hunks of the "Diff" mode, the whole file, a changed image, or the reason there is nothing to show.
    enum Pane { case hunks, file, images, empty }

    var pane = Pane.hunks {
        didSet {
            scroll.isHidden = pane != .hunks
            fileViewer.isHidden = pane != .file
            fileNotice.isHidden = pane != .file
            imageView.isHidden = pane != .images
            emptyState.isHidden = pane != .empty
            hunksOverview.isHidden = isEmbedded || pane != .hunks
            fileOverview.isHidden = isEmbedded || pane != .file
        }
    }
    /// Takes the place of the lines when there are none to show: binary files, pure renames, mode changes, no changes.
    let emptyState = EmptyStateView()
    /// Takes the place of the lines for a changed image.
    let imageView = ImageDiffView()
    /// Both sides of a changed image, or nil for any other file.
    var images: ImageDiffContent?
    /// The diff git applies hunks from, under the whitespace options.
    var diff: FileDiff?
    /// The same changes as a word diff, read in the "Diff" mode while that option is on.
    var words: FileDiff?
    /// The hunks whose lines are shown.
    var shown: FileDiff? { words ?? diff }
    /// The settings of the file shown, as it was read with them.
    var mode = DiffMode.diff
    var imageMode = ImageDiffMode.sideBySide
    var style = DiffLineStyle(options: DiffOptions())
    /// Every line of the file: the "Whole file" mode shows them, the "Diff" mode the unchanged ones between its hunks on request.
    var fileLines: [DiffLine] = []
    /// The unchanged lines the "Diff" mode shows around its hunks.
    var gaps = DiffGaps(hunks: [])
    /// The read of the whole file the first expanded gap waits for.
    var wholeFileRead: Task<Void, Never>?
    /// The file `gaps` belongs to; another file starts with its own gaps even when its hunks are equal.
    var gapsSelection: FileSelection?
    /// The whole file in the "Whole file" mode, below a notice about the file when there is one.
    let fileViewer: TextViewer
    let fileNotice = DiffNoticeView()
    var fileNoticeHeight: NSLayoutConstraint?
    /// The viewer's line each hunk starts with in the "Whole file" mode, where hunk navigation stops.
    var hunkStarts: [Int] = []
    /// What runs once the file asked for by `show` is in place.
    var readyActions: [() -> Void] = []

    /// The model reads the files and holds their settings. The diff for one file and the stack share the tab's; whichever shows files takes its events.
    init(staging: StagingUseCase, model: DiffViewModel, embedded: Bool = false) {
        self.staging = staging
        self.model = model
        isEmbedded = embedded
        view.takesKeys = !embedded
        scroll = embedded ? NestedScrollView() : NSScrollView()
        fileViewer = TextViewer(placement: embedded ? .nested : .standalone)
        super.init()
        view.onKey = { [weak self] key in self?.handleKey(key) ?? false }
        header.isEmbedded = embedded
        header.onClose = { [weak self] in self?.onClose?() }
        header.onModeChange = { [weak self] in self?.switchMode(to: $0) }
        header.onOptionsChange = { [weak self] in self?.changeOptions(to: $0) }
        header.onWrapsLinesChange = { [weak self] in self?.onWrapsLinesChange?($0) }
        header.onPrevious = { [weak self] in self?.jumpToHunk(forward: false) }
        header.onNext = { [weak self] in self?.jumpToHunk(forward: true) }
        header.onFileAction = { [weak self] in self?.runFileAction() }
        header.onImageModeChange = { [weak self] in self?.switchImageMode(to: $0) }
        imageView.onLoadLarge = { [weak self] in self?.loadLargeImages() }
        hunks.delegate = self
        hunks.keepsAllHunks = embedded
        fileViewer.onRewrap = { [weak self] in self?.linesRewrapped() }
        layout()
    }

    private func layout() {
        scroll.documentView = hunks
        scroll.hasVerticalScroller = !isEmbedded
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.surface0
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        emptyState.onAction = { [weak self] in self?.retry() }
        pane = .hunks
        headerLeading = header.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        headerTrailing = header.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        let fileNoticeHeight = fileNotice.heightAnchor.constraint(equalToConstant: 0)
        self.fileNoticeHeight = fileNoticeHeight
        for subview in [header, scroll, emptyState, imageView, fileNotice, fileViewer] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor),
            headerLeading,
            headerTrailing,
            header.heightAnchor.constraint(equalToConstant: Theme.Diff.headerHeight),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            emptyState.topAnchor.constraint(equalTo: header.bottomAnchor),
            emptyState.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emptyState.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emptyState.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            imageView.topAnchor.constraint(equalTo: header.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            fileNotice.topAnchor.constraint(equalTo: header.bottomAnchor),
            fileNotice.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            fileNotice.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            fileNoticeHeight,
            fileViewer.topAnchor.constraint(equalTo: fileNotice.bottomAnchor),
            fileViewer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            fileViewer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        if isEmbedded {
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor).isActive = true
            fileViewer.trailingAnchor.constraint(equalTo: view.trailingAnchor).isActive = true
        } else {
            hunksOverview.install(following: scroll, beside: scroll, in: view)
            fileOverview.install(following: fileViewer.scroll, beside: fileViewer, in: view)
        }
        if isEmbedded {
            embeddedHeight = view.heightAnchor.constraint(equalToConstant: Theme.Diff.headerHeight + Theme.Diff.stackedEmptyHeight)
            embeddedHeight?.isActive = true
        }
    }

    /// Room for every row, for the images, or for the empty state, plus a horizontal scroller that takes space.
    func fitEmbeddedHeight() {
        guard let embeddedHeight else { return }
        let lines = switch pane {
        case .images: Theme.Diff.stackedImageHeight
        case .file: (fileNoticeHeight?.constant ?? 0) + fileViewer.contentHeight
        case .hunks: hunks.contentHeight == 0 ? Theme.Diff.stackedEmptyHeight : hunks.contentHeight
        case .empty: Theme.Diff.stackedEmptyHeight
        }
        let scroller = scroll.hasHorizontalScroller && NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        embeddedHeight.constant = Theme.Diff.headerHeight + lines + scroller
    }

    /// The height an embedded diff takes in its stack.
    var fittedHeight: CGFloat { embeddedHeight?.constant ?? view.frame.height }

    /// What is at `y` of an embedded diff now, as a question for where it is once the lines wrapped anew.
    func anchor(at y: CGFloat) -> () -> CGFloat {
        let top = Theme.Diff.headerHeight
        switch pane {
        case .hunks:
            guard let anchor = hunks.anchor(at: y - top) else { return { y } }
            return { top + anchor() }
        case .file:
            let fileTop = top + (fileNoticeHeight?.constant ?? 0)
            let place = fileViewer.linePositions.place(at: y - fileTop)
            return { fileTop + self.fileViewer.linePositions.y(of: place) }
        case .images, .empty:
            return { y }
        }
    }

    /// The hunks follow the scroll view: which have views, and the sideways offset they all share.
    @objc private func scrolled(_ notification: Notification) {
        hunks.update()
    }

    // MARK: Actions

    private func runFileAction() {
        guard let selection, diff != nil else { return }
        if selection.isUnstageable { staging.unstage([selection.path]) } else { staging.stage([selection.path]) }
    }

    /// Stages or unstages the hunk, or only its selected lines when it has some.
    func runHunkAction(_ index: Int) {
        guard !style.options.changesHunks, let selection, let diff, diff.hunks.indices.contains(index) else { return }
        let lines = hunks.selectedLines(ofHunk: index)
        if !lines.isEmpty { return runLineAction(changedLines(lines, inHunk: index), inHunk: index, discarding: false) }
        if selection.isUnstageable { staging.unstage(diff.hunks[index], of: diff) } else { staging.stage(diff.hunks[index], of: diff) }
    }

    /// Discards the hunk, or only its selected lines when it has some.
    func discardHunk(_ index: Int) {
        guard !style.options.changesHunks, let selection, selection.isStageable, let diff, diff.hunks.indices.contains(index) else { return }
        let lines = hunks.selectedLines(ofHunk: index)
        if !lines.isEmpty { return runLineAction(changedLines(lines, inHunk: index), inHunk: index, discarding: true) }
        staging.discard(diff.hunks[index], of: diff, untracked: selection.source == .untracked)
    }

    /// Near the end of the file several hunks can share one scroll position; a jump goes to the next hunk that actually moves the view, and beeps when none does.
    private func jumpToHunk(forward: Bool) {
        if pane == .file { return jumpToChange(forward: forward) }
        let current = clipView?.bounds.minY ?? 0
        let top = hunks.hunk(at: current)
        let all = Array(0..<hunks.hunkCount)
        let candidates = forward ? all.filter { $0 > top } : all.filter { $0 <= top }.reversed()
        let target = candidates.first { forward ? offset(ofHunk: $0) > current : offset(ofHunk: $0) < current }
        guard let target else { NSSound.beep(); return }
        scrollToTop(hunk: target)
    }

    /// The same in the whole file: by the viewer's lines and offsets.
    func jumpToChange(forward: Bool) {
        let top = fileViewer.topLine
        let current = fileViewer.topOffset
        let offset = { (line: Int) in min(self.fileViewer.linePositions.y(ofLine: line), self.fileViewer.lastTopOffset) }
        let candidates = forward ? hunkStarts.filter { $0 > top } : hunkStarts.filter { $0 < top }.reversed()
        let target = candidates.first { forward ? offset($0) > current : offset($0) < current }
        guard let target else { NSSound.beep(); return }
        fileViewer.scrollToTop(line: target, resettingSideways: false)
    }

    private var clipView: NSClipView? { scroll.contentView }

    /// Where a hunk starts goes to the top of the view, unless that would show empty space below the last line: then the last line sits at the bottom. Without a hunk, the top.
    func scrollToTop(hunk: Int?, resettingSideways: Bool = false) {
        let x = resettingSideways ? 0 : scroll.contentView.bounds.minX
        scroll.contentView.scroll(to: NSPoint(x: x, y: hunk.map(offset(ofHunk:)) ?? 0))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// The vertical scroll offset that brings a hunk to the top, clamped to the document. `NSClipView.scroll(to:)` takes any point as given.
    private func offset(ofHunk hunk: Int) -> CGFloat {
        guard let clipView else { return 0 }
        let lastOffset = max(0, hunks.frame.height - clipView.bounds.height)
        return min(max(0, hunks.offset(ofHunk: hunk)), lastOffset)
    }

    /// Hunks of a word diff or a diff without some whitespace do not match the file; staging or discarding them needs the plain diff.
    var hunkBlockedReason: String? {
        guard style.options.changesHunks else { return nil }
        return String(localized: "diff.hunk.blockedByOptions", defaultValue: "Turn off Word Diff and the Ignore options to stage or discard single hunks. Whole files can still be staged.", bundle: .module, comment: "Tooltip of the disabled hunk buttons while the diff options change the hunks")
    }

    // MARK: - Commands

    var keyState: DiffKeyState {
        let showsWholeFile = pane == .file
        let onlyContext = hunks.selectedHunk.map { changedLines(hunks.selectedLines(ofHunk: $0), inHunk: $0).isEmpty } ?? false
        return DiffKeyState(hasFocus: DiffRootView.focused(in: view.window) === view, stops: showsWholeFile ? hunkStarts.count : hunks.hunkCount, showsWholeFile: showsWholeFile, hunksChanged: style.options.changesHunks, selectsOnlyContext: onlyContext, isStageable: selection?.isStageable == true, isUnstageable: selection?.isUnstageable == true)
    }

    func stagingCommands() -> [Command] {
        let keys = keyState
        guard keys.hasFocus else { return [] }
        let lines = hunks.selectedHunk != nil
        return [
            Command(lines ? .stageLines : .stageHunk, blocker: CommandRules.stageHunk(keys), action: .run { [weak self] in self?.runCurrentHunkAction() }),
            Command(lines ? .unstageLines : .unstageHunk, blocker: CommandRules.unstageHunk(keys), action: .run { [weak self] in self?.runCurrentHunkAction() }),
            Command(lines ? .toggleLines : .toggleHunk, blocker: CommandRules.toggleHunk(keys), action: .run { [weak self] in self?.runCurrentHunkAction() }),
            Command(lines ? .discardLines : .discardHunk, blocker: CommandRules.discardHunk(keys), action: .run { [weak self] in self?.discardCurrentHunk() }),
        ]
    }

    func commands(_ state: CommandRules.State) -> [Command] {
        let keys = keyState
        return [
            Command(.nextHunk, blocker: CommandRules.stepHunk(keys), action: .run { [weak self] in self?.stepHunk(forward: true) }),
            Command(.previousHunk, blocker: CommandRules.stepHunk(keys), action: .run { [weak self] in self?.stepHunk(forward: false) }),
            Command(.nextFile, blocker: CommandRules.stepFile(keys), action: .run { [weak self] in self?.onStepFile?(1) }),
            Command(.previousFile, blocker: CommandRules.stepFile(keys), action: .run { [weak self] in self?.onStepFile?(-1) }),
        ]
    }

    /// One key typed inside the diff; a key the diff does not use goes on, a used one that cannot act now beeps.
    func handleKey(_ key: String) -> Bool {
        let keys = keyState
        let blocker: CommandRules.Blocker?
        let run: () -> Void
        switch key {
        case "j": (blocker, run) = (CommandRules.stepHunk(keys), { self.stepHunk(forward: true) })
        case "k": (blocker, run) = (CommandRules.stepHunk(keys), { self.stepHunk(forward: false) })
        case "n": (blocker, run) = (CommandRules.stepFile(keys), { self.onStepFile?(1) })
        case "p": (blocker, run) = (CommandRules.stepFile(keys), { self.onStepFile?(-1) })
        case "s": (blocker, run) = (CommandRules.stageHunk(keys), runCurrentHunkAction)
        case "u": (blocker, run) = (CommandRules.unstageHunk(keys), runCurrentHunkAction)
        case " ": (blocker, run) = (CommandRules.toggleHunk(keys), runCurrentHunkAction)
        case "d": (blocker, run) = (CommandRules.discardHunk(keys), discardCurrentHunk)
        default: return false
        }
        if blocker == nil { run() } else { NSSound.beep() }
        return true
    }

    /// `j` and `k`: the next or previous hunk becomes current and moves to the top; in the "Whole file" mode the next or previous change.
    func stepHunk(forward: Bool) {
        if pane == .file { return jumpToChange(forward: forward) }
        let top = hunks.hunk(at: scroll.contentView.bounds.minY)
        guard let target = HunkNavigation.target(current: hunks.currentHunk, top: top, count: hunks.hunkCount, forward: forward) else { NSSound.beep(); return }
        hunks.currentHunk = target
        scrollToTop(hunk: target)
    }

    /// The hunk with selected lines, else the current one, else the one at the top of the view.
    private var actionHunk: Int? {
        guard hunks.hunkCount > 0 else { return nil }
        return hunks.selectedHunk ?? hunks.currentHunk ?? hunks.hunk(at: scroll.contentView.bounds.minY)
    }

    /// Staging or unstaging follows the side the diff shows, as the hunk's own button does; the rules keep `s` to unstaged and `u` to staged changes.
    func runCurrentHunkAction() {
        guard let hunk = actionHunk else { return }
        hunks.currentHunk = hunk
        runHunkAction(hunk)
    }

    func discardCurrentHunk() {
        guard let hunk = actionHunk else { return }
        hunks.currentHunk = hunk
        discardHunk(hunk)
    }
}

/// The lines of one stacked file scroll sideways themselves; vertical scrolling belongs to the stack around them.
final class NestedScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        NSEvent.split(event, sideways: { super.scrollWheel(with: $0) }, vertical: { nextResponder?.scrollWheel(with: $0) })
    }
}

/// A line's place on both sides of the comparison; nil on the side it does not exist.
struct NumberPair: Hashable {
    let old: Int?
    let new: Int?

    init(_ line: DiffLine) {
        old = line.oldNumber
        new = line.newNumber
    }
}


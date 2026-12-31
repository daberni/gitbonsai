import GitBonsaiCore
import AppKit
import CodeEditTextView
import GitEngine
import TextViewerModel

/// What the text of a diff asks of its owner for the views in it.
@MainActor
protocol DiffTextViewDelegate: AnyObject {
    func configure(_ header: DiffHeaderView, for file: DiffFile)
    func configure(_ header: DiffHunkView, hunk: Int)
    func contextMenuItems(for selectedLines: [Int: IndexSet]) -> [NSMenuItem]
    /// Shows more of gap `gap`: 0 is before the file's first hunk, the hunk count after the last.
    func expandGap(_ gap: Int, _ direction: DiffGaps.Direction, of file: DiffFile)
    func loadLargeImages(of file: DiffFile)
    func retry()
    /// Lines of the file came into view that have no colours yet.
    func colour(_ file: DiffFile)
}

/// Every file of a diff in one text viewer, with two more over it for the hunks whose versions stand side by side. Above the text stands the header of the file at its top, until the next file's header pushes it out and takes its place. The other headers of files and hunks, the rows over hidden lines, notices, images and messages lie over lines of the text that only keep room for them.
/// Only what is in view has views, and they are reused as it scrolls, so a diff of any length costs what fits on screen.
@MainActor
final class DiffTextView: NSView {
    weak var delegate: DiffTextViewDelegate?
    /// The text across the whole width; it scrolls the diff.
    private let main = DiffPane()
    var viewer: TextViewer { main.viewer }
    /// The versions side by side; made for the first file that shows them.
    private(set) var sidesView: DiffSidesView?
    /// Where the changes sit in the whole text.
    let overview = OverviewRuler()
    private(set) var text = DiffText([], viewHeight: 0, fitsSides: false)
    /// The header above the text, of the file at the top.
    let fileHeader = DiffHeaderView()
    /// Where long lines go on in a row below instead of off to the right.
    var wrapsLines = false {
        didSet {
            guard wrapsLines != oldValue else { return }
            viewer.wrapsLines = wrapsLines
            keepingSidesPlace { sidesView?.wrapsLines = wrapsLines }
        }
    }
    /// The room the overview strip takes beside the headers' buttons changed.
    var onOverviewWidthChange: (() -> Void)?
    /// The selected lines, by hunk, counted from the first line shown of each. Side by side, the lines opposite the selected ones of the same change belong to them.
    private(set) var selectedLines: [Int: IndexSet] = [:]
    /// The hunk the single-key commands step to and act on; its header is marked.
    var currentHunk: Int? { didSet { if currentHunk != oldValue { markCurrentHunk() } } }
    /// Room glass panels cover at the sides; grounds and washes run underneath, everything else keeps beside them.
    var sideInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0) {
        didSet {
            viewer.sideInsets = sideInsets
            overview.trailingInset = sideInsets.trailing
            needsLayout = true
            placeViews()
        }
    }

    /// The views over the text.
    private let overlay = DiffOverlayView()
    /// The headers of files, over the text and the room above it, which they slide into.
    private let headers = DiffOverlayView()
    private var pinnedFile: Int?
    /// The views in use, by the index of their spacer.
    private var placed: [Int: NSView] = [:]
    private var unused: [ObjectIdentifier: [NSView]] = [:]
    /// A copy of the header of the hunk at the top, pinned there while the hunk's own is scrolled out, so the hunk can be staged without scrolling back.
    private let stickyHeader = DiffHunkView()
    /// The hunk whose header is pinned.
    private(set) var stickyHunk: Int?
    /// The heights of the sides are being handed over.
    private var isFittingSides = false
    /// The texts of the diff, the one the others lie over first.
    private var panes: [DiffPane] {
        guard let sidesView, !sidesView.isHidden else { return [main] }
        return [main, sidesView.old, sidesView.new]
    }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        stickyHeader.isHidden = true
        stickyHeader.setAccessibilityIdentifier("diff.hunk.sticky")
        fileHeader.isHidden = true
        viewer.headerRoom = Theme.Diff.headerHeight
        for overlay in [overlay, headers] {
            overlay.clipsToBounds = true
            overlay.scroll = viewer.scroll
        }
        headers.groundHeight = Theme.Diff.headerHeight
        overview.onRestingWidthChange = { [weak self] in
            self?.placeViews()
            self?.onOverviewWidthChange?()
        }
        viewer.onLinesMoved = { [weak self] in self?.linesMoved() }
        viewer.onRewrap = { [weak self] in self?.placeSides() }
        viewer.onGoToLine = { [weak self] in self?.goToLine(numbered: $0) }
        viewer.searchedViewers = { [weak self] in self?.panes.map(\.viewer) ?? [] }
        wire(main)

        overlay.addSubview(stickyHeader)
        headers.addSubview(fileHeader)
        addConstrainedSubviews([viewer, overlay, headers])
        NSLayoutConstraint.activate([
            viewer.topAnchor.constraint(equalTo: topAnchor),
            viewer.leadingAnchor.constraint(equalTo: leadingAnchor),
            viewer.bottomAnchor.constraint(equalTo: bottomAnchor),
            overlay.topAnchor.constraint(equalTo: viewer.scroll.topAnchor),
            overlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            overlay.bottomAnchor.constraint(equalTo: bottomAnchor),
            headers.topAnchor.constraint(equalTo: overlay.topAnchor, constant: -Theme.Diff.headerHeight),
            headers.leadingAnchor.constraint(equalTo: leadingAnchor),
            headers.trailingAnchor.constraint(equalTo: trailingAnchor),
            headers.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        overview.install(following: viewer.scroll, beside: viewer, in: self)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        if fitsSides != text.fitsSides, text.files.contains(where: \.comparesSides) {
            relayText()
        } else if text.fit(viewHeight: overlay.bounds.height) {
            viewer.resize(spacers: spacerHeights)
        }
        layOutSides()
        linesMoved()
    }

    /// A click beside the buttons of a header brings the focus to the text, for the keys of the diff.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(viewer.textView)
    }

    // MARK: Showing

    /// Lays the files out anew. What is at the top stays there with `keep`, except that a file of `restarted` opens anew.
    func show(_ files: [DiffFile], scroll: DiffViewModel.Scroll, restarted: [DiffFile] = []) {
        let new = DiffText(files, viewHeight: overlay.bounds.height, fitsSides: fitsSides)
        pinnedFile = nil
        if new.hasSameLines(as: text) {
            // The same files read again, as whenever the app becomes active, keep their selection.
            text = new
            main.take(new.main)
            if let sides = new.sides { sidesView?.take(sides) }
            fitSides()
            placed.forEach(configure)
            configureStickyHeader()
            linesMoved()
        } else {
            replaceText(with: new, restarted: restarted)
        }
        showOverview()
        if case .start(let sideways) = scroll {
            currentHunk = nil
            scrollToStart(sideways: sideways)
        }
    }

    private func replaceText(with new: DiffText, restarted: [DiffFile]) {
        let place = place(in: new, restarted: restarted)
        // The same files keep a selection the change of their text comes after, as when the row after the last hunk leaves.
        let selections = new.hasSameFiles(as: text) || new.hasSameText(as: text) ? panes.map(KeptSelection.init) : []
        removeViews()
        sidesView?.clear()
        text = new
        selectedLines = [:]
        currentHunk = HunkNavigation.kept(current: currentHunk, count: new.hunks.count)
        let rooms = IndexSet(new.spacers.filter { if case .sides = $0.part { true } else { false } }.map(\.line))
        main.show(new.main, spacers: spacerHeights, isPlain: rooms.contains)
        showSides()
        selections.forEach { $0.restore() }
        viewer.layoutSubtreeIfNeeded()
        // The bar searched the main text as it was shown, before the sides had theirs.
        if new.sides != nil, !viewer.findBar.isHidden { viewer.findBar.searchAgain() }
        viewer.scrollText(to: place())
        colourVisibleLines()
    }

    /// The width crossed the one two versions need: the files show the other way with the same hunk at the top.
    private func relayText() {
        let top = topHunk.map { hunk in (hunk, viewer.topOffset - viewer.linePositions.y(ofLine: text.hunks[hunk].line)) }
        replaceText(with: DiffText(text.files, viewHeight: overlay.bounds.height, fitsSides: fitsSides), restarted: [])
        showOverview()
        guard let (hunk, distance) = top else { return }
        let lines = text.lines(ofHunk: hunk)
        viewer.scrollText(to: viewer.linePositions.y(ofLine: lines.lowerBound) + min(distance, viewer.linePositions.height(ofLines: lines)))
    }

    private var spacerHeights: [(line: Int, height: CGFloat)] { text.spacers.map { ($0.line, $0.height) } }

    /// What is at the top now, as a question for where it is once `new` is laid out: as far below the start of its file as now. The file that follows takes the place of one that left.
    private func place(in new: DiffText, restarted: [DiffFile]) -> () -> CGFloat {
        let top = viewer.topOffset
        guard let index = text.file(atLine: viewer.topLine) else { return { 0 } }
        let file = text.files[index]
        let distance = top - viewer.linePositions.y(ofLine: text.contentStart(ofFile: index))
        guard let next = new.files.firstIndex(where: { $0 === file }), !restarted.contains(where: { $0 === file }) else {
            let opened = new.files.firstIndex { $0 === file } ?? min(index, new.files.count - 1)
            let line = new.files.isEmpty ? 0 : new.openingLine(ofFile: opened)
            return { [viewer] in viewer.linePositions.y(ofLine: line) }
        }
        let start = new.contentStart(ofFile: next)
        return { [viewer] in viewer.linePositions.y(ofLine: start) + distance }
    }

    private func scrollToStart(sideways: Bool) {
        viewer.scrollToTop(line: text.files.isEmpty ? 0 : text.openingLine(ofFile: 0), resettingSideways: sideways)
        if sideways { sidesView?.scrollToLeadingEdge() }
    }

    private func showOverview() {
        overview.isHidden = text.isPlaceholder
        overview.marks = text.overview(viewer.linePositions, old: sidesView?.old.viewer.linePositions, new: sidesView?.new.viewer.linePositions)
    }

    // MARK: Sides

    /// A diff opens before its view has a width; the versions then stand side by side, so the text is not laid out a second time once it has one.
    private var fitsSides: Bool { bounds.width == 0 || bounds.width - sideInsets.leading - sideInsets.trailing >= Theme.Diff.sidesMinimumWidth }

    /// Shows the versions side by side that the new text keeps room for.
    private func showSides() {
        guard let sides = text.sides else {
            sidesView?.isHidden = true
            return
        }
        let sidesView = sidesView ?? makeSidesView()
        sidesView.isHidden = false
        layOutSides()
        sidesView.show(sides)
        fitSides()
    }

    private func makeSidesView() -> DiffSidesView {
        let view = DiffSidesView()
        view.scroll = viewer.scroll
        view.wrapsLines = wrapsLines
        view.onScroll = { [weak self] top in
            self?.viewer.scrollText(to: top)
            // At either end the main text stays, and so do the sides.
            self?.linesMoved()
        }
        for side in [DiffColumn.Side.old, .new] {
            let pane = view.pane(side)
            wire(pane)
            pane.viewer.findHost = viewer
            pane.viewer.onReveal = { [weak self, weak view] line in
                guard let self, let top = view?.top(showing: line, on: side, at: overlay.bounds.height / 2) else { return }
                viewer.scrollText(to: top)
            }
        }
        view.old.viewer.onFocusChange = { [weak view] in view?.new.viewer.backdrop.needsDisplay = true }
        view.new.viewer.onFocusChange = { [weak view] in view?.old.viewer.backdrop.needsDisplay = true }
        addSubview(view, positioned: .below, relativeTo: overlay)
        sidesView = view
        return view
    }

    /// The sides take the place of the overlay, whose frame is known before the main text is laid out.
    private func layOutSides() {
        guard let sidesView, !sidesView.isHidden else { return }
        let insets = (leading: sideInsets.leading, trailing: sideInsets.trailing + overview.restingWidth)
        guard sidesView.frame != overlay.frame || sidesView.sideInsets != insets else { return }
        keepingSidesPlace {
            sidesView.frame = overlay.frame
            sidesView.sideInsets = insets
            sidesView.needsLayout = true
            sidesView.layoutSubtreeIfNeeded()
        }
    }

    /// Lines of the sides wrap anew in `change`; the line at the top stays there.
    private func keepingSidesPlace(_ change: () -> Void) {
        let anchor = sidesView?.anchor(at: viewer.topOffset)
        change()
        fitSides()
        if let anchor, let sidesView { viewer.scrollText(to: sidesView.top(of: anchor)) }
    }

    /// Gives the pairs the room they need in the main text.
    private func fitSides() {
        guard let sidesView, sidesView.sides != nil, text.sides != nil else { return }
        if text.fit(sides: sidesView.pairHeights) {
            isFittingSides = true
            viewer.resize(spacers: spacerHeights)
            isFittingSides = false
        }
        placeSides()
    }

    /// The lines of the main text took other places.
    private func placeSides() {
        // Until the sides have their new text, nothing of it can be placed.
        guard !isFittingSides, text.sides == nil || sidesView?.sides != nil else { return }
        if let sides = text.sides, let sidesView {
            let positions = viewer.linePositions
            sidesView.place(at: sides.pairs.map { positions.y(ofLine: $0.room) }, height: positions.height)
            // Each side kept its own line at the top, and the main text may not scroll after this.
            sidesView.follow(top: viewer.topOffset)
        }
        showOverview()
    }

    // MARK: Hunks

    /// The line of the file as it is now to go on with in the editor, counted from 0, and how far below the top it stands: the one with the caret while that is in view, else the first in view.
    var editingPlace: (line: Int, offset: CGFloat) {
        let height = viewer.scroll.contentView.bounds.height
        let shown = panes.filter { $0.column?.side != .old }.reversed()
        func place(from line: Int, in pane: DiffPane) -> (line: Int, offset: CGFloat)? {
            guard let column = pane.column, let found = (line..<max(line, column.document.lineCount)).first(where: { column.line($0)?.newNumber != nil }), let number = column.line(found)?.newNumber else { return nil }
            let offset = pane.viewer.linePositions.y(ofLine: found) - pane.viewer.topOffset
            return (0...height).contains(offset) ? (number - 1, offset) : nil
        }
        for pane in shown {
            if let caret = pane.viewer.selections.first?.start.line, let place = place(from: caret, in: pane) { return place }
        }
        // The line at the very top may be cut off.
        return shown.lazy.compactMap { pane in place(from: pane.viewer.topLine, in: pane) ?? place(from: pane.viewer.topLine + 1, in: pane) }.first ?? (0, 0)
    }

    /// The hunk at the top of the view.
    var topHunk: Int? { text.hunk(atLine: viewer.topLine) }

    /// The scroll offset that brings a hunk to the top, unless that would show empty space below the last line.
    func offset(ofHunk hunk: Int) -> CGFloat {
        min(viewer.linePositions.y(ofLine: text.hunks[hunk].line), viewer.lastTopOffset)
    }

    func scrollToTop(hunk: Int) { viewer.scrollText(to: offset(ofHunk: hunk)) }

    /// The file whose header is above the text.
    var topFile: Int? { text.pinnedFile(atLine: viewer.topLine) }

    /// Brings the next or previous file to the top; false past either end, also when the files left are all in view.
    func stepFile(forward: Bool) -> Bool {
        guard let file = topFile.map({ $0 + (forward ? 1 : -1) }), text.files.indices.contains(file) else { return false }
        let target = min(viewer.linePositions.y(ofLine: text.contentStart(ofFile: file)), viewer.lastTopOffset)
        guard !forward || target > viewer.topOffset else { return false }
        viewer.scrollText(to: target)
        return true
    }

    // MARK: Selection

    private func wire(_ pane: DiffPane) {
        pane.viewer.onSelectionChange = { [weak self, weak pane] in self?.selectionChanged(in: pane, to: $0) }
        pane.viewer.contextMenuItems = { [weak self, weak pane] in self?.menuItems(clickedLine: $0, in: pane) ?? [] }
    }

    /// Only one of the texts has a selection.
    private func selectionChanged(in pane: DiffPane?, to selections: [TextSelection]) {
        guard let pane else { return }
        if !selections.isEmpty { for other in panes where other !== pane { other.viewer.clearSelection() } }
        let before = selectedLines
        let own = panes.first { !$0.selectedLines.isEmpty }
        selectedLines = own.map { withOpposite($0.selectedLines, in: $0) } ?? [:]
        markOppositeLines(of: own)
        guard selectedLines != before else { return }
        if let first = selectedLines.keys.min(), before.isEmpty || currentHunk.map({ selectedLines[$0] == nil }) == true { currentHunk = first }
        for (index, view) in placed {
            guard case .hunk(let hunk) = text.spacers[index].part, before[hunk] != nil || selectedLines[hunk] != nil else { continue }
            configure(index, view)
        }
        configureStickyHeader()
    }

    private func withOpposite(_ lines: [Int: IndexSet], in pane: DiffPane) -> [Int: IndexSet] {
        guard let sides = text.sides, pane !== main else { return lines }
        return lines.merging(sides.opposite(of: lines)) { $0.union($1) }
    }

    private func markOppositeLines(of pane: DiffPane?) {
        guard let sides = text.sides, let sidesView else { return }
        for side in [DiffColumn.Side.old, .new] {
            let other = sidesView.pane(side)
            let opposite = pane.flatMap { $0 === main || $0 === other ? nil : ($0.viewer, sides.lines(at: sides.opposite(of: $0.selectedLines), on: side)) }
            if opposite != nil || other.viewer.linesSelectedWith != nil { other.viewer.linesSelectedWith = opposite }
        }
    }

    /// A right-click inside the selection acts on the selection; anywhere else on the clicked line alone, as if it were selected.
    private func menuItems(clickedLine: Int?, in pane: DiffPane?) -> [NSMenuItem] {
        guard let pane, let column = pane.column else { return [] }
        let selected = pane.viewer.linesWithSelectedText
        let lines = clickedLine.map { selected.contains($0) ? selected : [$0] } ?? selected
        return delegate?.contextMenuItems(for: withOpposite(column.byHunk(lines), in: pane)) ?? []
    }

    /// Goes to the line with a number in the file with the caret, or else in the one at the top.
    private func goToLine(numbered number: Int) {
        let caretFile = panes.lazy.compactMap { pane in pane.viewer.selections.first.flatMap { pane.column?.block(atLine: $0.start.line)?.file } }.first
        guard let file = caretFile ?? text.file(atLine: viewer.topLine), let (side, line) = text.line(numbered: number, inFile: file) else { return NSSound.beep() }
        let pane = side.flatMap { sidesView?.pane($0) } ?? main
        pane.viewer.goToLine(line)
    }

    // MARK: Views over the text

    private func linesMoved() {
        sidesView?.follow(top: viewer.topOffset)
        placeViews()
        colourVisibleLines()
    }

    private func placeViews() {
        let positions = viewer.linePositions
        // While the text is being replaced, its lines are not laid out yet.
        guard main.isLaidOut else { return }
        let top = viewer.topOffset
        let height = overlay.bounds.height
        let first = text.firstSpacer(from: positions.line(at: top))
        var end = first
        while end < text.spacers.count, positions.y(ofLine: text.spacers[end].line) < top + height { end += 1 }
        for (index, view) in placed where !(first..<end).contains(index) { recycle(view, at: index) }
        for index in first..<end {
            let spacer = text.spacers[index]
            guard let view = placed[index] ?? makeView(for: index) else { continue }
            let y = positions.y(ofLine: spacer.line) - top
            view.frame = if case .header = spacer.part { fileHeaderFrame(y: y) } else { CGRect(x: 0, y: y, width: overlay.bounds.width, height: spacer.height) }
            inset(view)
        }
        placeStickyHeader(top: top)
        placeFileHeader(top: top)
        let views = placed.sorted { $0.key < $1.key }.map(\.value) + (stickyHeader.isHidden ? [] : [stickyHeader])
        var covered = views.map { viewer.textView.convert($0.bounds, from: $0) }
        if let sidesView, !sidesView.isHidden {
            sidesView.keepPointer(from: views)
            covered += sidesView.coveredRects.map { viewer.textView.convert($0, from: sidesView) }
        }
        viewer.coveredRects = covered
    }

    /// A header of a file whose top is `y` below the top of the text.
    private func fileHeaderFrame(y: CGFloat) -> CGRect {
        CGRect(x: sideInsets.leading, y: y + Theme.Diff.headerHeight, width: max(headers.bounds.width - sideInsets.leading - sideInsets.trailing, 0), height: Theme.Diff.headerHeight)
    }

    /// The next file pushes the header out from where the space above it starts.
    private func placeFileHeader(top: CGFloat) {
        let file = topFile
        fileHeader.isHidden = file == nil
        guard let file else { return pinnedFile = nil }
        if pinnedFile != file {
            pinnedFile = file
            delegate?.configure(fileHeader, for: text.files[file])
        }
        let end = file + 1 < text.starts.count ? viewer.linePositions.y(ofLine: text.starts[file + 1]) : .infinity
        fileHeader.frame = fileHeaderFrame(y: min(end - top, 0) - Theme.Diff.headerHeight)
        inset(fileHeader)
    }

    private func inset(_ view: NSView) {
        // The buttons of every header keep clear of the overview strip.
        let buttonInsets = (leading: sideInsets.leading, trailing: sideInsets.trailing + overview.restingWidth)
        switch view {
        case let view as DiffHeaderView where view.trailingInset != overview.restingWidth: view.trailingInset = overview.restingWidth
        case let view as DiffHunkView where view.sideInsets != buttonInsets: view.sideInsets = buttonInsets
        case let view as DiffGapView where view.leadingInset != sideInsets.leading: view.leadingInset = sideInsets.leading
        case let view as DiffNoticeView where view.leadingInset != sideInsets.leading: view.leadingInset = sideInsets.leading
        case let view as EmptyStateView where view.sideInsets != sideInsets: view.sideInsets = sideInsets
        case let view as ImageDiffView where view.sideInsets != sideInsets: view.sideInsets = sideInsets
        default: break
        }
    }

    /// Nil where the room stays empty.
    private func makeView(for index: Int) -> NSView? {
        let spacer = text.spacers[index]
        let view: NSView
        switch spacer.part {
        case .space, .sides: return nil
        case .header: view = reused(DiffHeaderView.self, in: headers) { DiffHeaderView() }
        case .notice: view = reused(DiffNoticeView.self) { DiffNoticeView() }
        case .hunk: view = reused(DiffHunkView.self) { DiffHunkView() }
        case .gap: view = reused(DiffGapView.self) { DiffGapView() }
        case .placeholder: view = if case .images = text.files[spacer.file].content { reused(ImageDiffView.self) { ImageDiffView() } } else { reused(EmptyStateView.self) { EmptyStateView() } }
        }
        placed[index] = view
        configure(index, view)
        return view
    }

    private func reused<View: NSView>(_ type: View.Type, in parent: NSView? = nil, _ make: () -> View) -> View {
        if let view = unused[ObjectIdentifier(type)]?.popLast() as? View {
            view.isHidden = false
            return view
        }
        let view = make()
        (parent ?? overlay).addSubview(view, positioned: .below, relativeTo: parent == nil ? stickyHeader : fileHeader)
        return view
    }

    private func recycle(_ view: NSView, at index: Int) {
        placed[index] = nil
        view.isHidden = true
        unused[ObjectIdentifier(type(of: view)), default: []].append(view)
    }

    private func removeViews() {
        placed.forEach { recycle($1, at: $0) }
        stickyHunk = nil
        stickyHeader.isHidden = true
    }

    private func configure(_ index: Int, _ view: NSView) {
        let spacer = text.spacers[index]
        let file = text.files[spacer.file]
        switch (spacer.part, view) {
        case (.header, let view as DiffHeaderView):
            delegate?.configure(view, for: file)
        case (.notice(let notice), let view as DiffNoticeView):
            view.text = notice
        case (.hunk(let hunk), let view as DiffHunkView):
            configure(view, hunk: hunk)
        case (.gap(let gap, let direction), let view as DiffGapView):
            view.show(hidden: file.gaps.hidden[gap], direction: direction)
            view.onExpand = { [weak self] in self?.delegate?.expandGap(gap, direction, of: file) }
        case (.placeholder, let view as ImageDiffView):
            guard case .images(let old, let new, let mode) = file.content else { return }
            view.show(old: old, new: new, mode: mode)
            view.onLoadLarge = { [weak self] in self?.delegate?.loadLargeImages(of: file) }
        case (.placeholder, let view as EmptyStateView):
            guard case .message(let message) = file.content else { return }
            view.show(message)
            view.onAction = { [weak self] in self?.delegate?.retry() }
        default: break
        }
    }

    /// A setting changed that every file's header shows.
    func configureFileHeaders() {
        for (index, view) in placed where view is DiffHeaderView { configure(index, view) }
        if let pinnedFile { delegate?.configure(fileHeader, for: text.files[pinnedFile]) }
    }

    private func configure(_ header: DiffHunkView, hunk: Int) {
        delegate?.configure(header, hunk: hunk)
        header.isCurrent = hunk == currentHunk
    }

    private func markCurrentHunk() {
        for (index, view) in placed {
            if case .hunk(let hunk) = text.spacers[index].part { (view as? DiffHunkView)?.isCurrent = hunk == currentHunk }
        }
        stickyHeader.isCurrent = stickyHunk != nil && stickyHunk == currentHunk
    }

    private func placeStickyHeader(top: CGFloat) {
        let positions = viewer.linePositions
        // Where the pinned header's top is, in the text; nil while the hunk's own header is in view.
        var pinned: CGFloat?
        if let hunk = topHunk, text.hunks[hunk].hasHeader {
            let lines = text.lines(ofHunk: hunk)
            let end = positions.y(ofLine: lines.upperBound)
            // The next header pushes it up.
            if top > positions.y(ofLine: lines.lowerBound), top < end { pinned = min(top, end - Theme.Diff.hunkHeight) }
            if pinned != nil, stickyHunk != hunk {
                stickyHunk = hunk
                configureStickyHeader()
            }
        }
        stickyHeader.isHidden = pinned == nil
        guard let pinned else { return stickyHunk = nil }
        stickyHeader.frame = CGRect(x: 0, y: pinned - top, width: overlay.bounds.width, height: Theme.Diff.hunkHeight)
        inset(stickyHeader)
    }

    private func configureStickyHeader() {
        if let stickyHunk { configure(stickyHeader, hunk: stickyHunk) }
    }

    // MARK: Colours

    /// Syntax colours of a file arrived, and with them how many lines follow its last hunk.
    func recolour(_ file: DiffFile) {
        guard let index = text.files.firstIndex(where: { $0 === file }) else { return }
        for (place, view) in placed where view is DiffGapView && text.spacers[place].file == index { configure(place, view) }
        panes.forEach { $0.forgetColours(ofFile: index) }
        colourVisibleLines()
    }

    /// Colours the lines in view that have none yet, and asks for the colours of files that come into view.
    private func colourVisibleLines() {
        let positions = viewer.linePositions
        let top = viewer.topOffset
        let height = overlay.bounds.height
        guard height > 0, main.isLaidOut else { return }
        let visible = positions.line(at: top)...positions.line(at: top + height)
        guard let first = text.file(atLine: visible.lowerBound), let last = text.file(atLine: visible.upperBound) else { return }
        for file in text.files[first...last] where file.needsColours {
            file.needsColours = false
            delegate?.colour(file)
        }
        panes.forEach { $0.colourVisibleLines() }
    }

    // MARK: Views in use

    /// The header of a hunk in view, for tests.
    func header(ofHunk hunk: Int) -> DiffHunkView? {
        placed.first { if case .hunk(hunk) = text.spacers[$0.key].part { true } else { false } }?.value as? DiffHunkView
    }

    /// The images or message in place of a file's lines while in view, for tests.
    func placeholder(ofFile file: Int) -> NSView? {
        placed.first { if case .placeholder = text.spacers[$0.key].part { text.spacers[$0.key].file == file } else { false } }?.value
    }

    var pinnedHeader: DiffHunkView? { stickyHunk == nil ? nil : stickyHeader }
}

/// What is selected in a pane, to select it again in the pane's next text where that is the same up to the end of the selection.
@MainActor
private struct KeptSelection {
    private let textView: TextView
    private let ranges: [NSRange]
    private let text: String

    init(_ pane: DiffPane) {
        textView = pane.viewer.textView
        ranges = textView.selectionManager.textSelections.map(\.range)
        text = (textView.string as NSString).substring(to: ranges.map(\.upperBound).max() ?? 0)
    }

    func restore() {
        guard !ranges.isEmpty, textView.string.hasPrefix(text) else { return }
        textView.selectionManager.setSelectedRanges(ranges)
    }
}

/// Holds the views over the text. Between them the mouse reaches the text, and scrolling over them scrolls it.
private final class DiffOverlayView: NSView {
    weak var scroll: NSScrollView?
    /// How much of the top has the headers' ground, which shows in the space between two files.
    var groundHeight: CGFloat = 0

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.surface1.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: groundHeight).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func scrollWheel(with event: NSEvent) { scroll?.scrollWheel(with: event) }
}

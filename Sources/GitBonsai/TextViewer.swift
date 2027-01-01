import GitBonsaiCore
import AppKit
import Carbon.HIToolbox
import CodeEditTextView
import TextViewerModel

/// The text viewer every file view shares, read-only unless a caller lets it be edited, as the result of a merge: monospaced text, a gutter of line numbers and an optional side column, line decorations from the caller and syntax colours.
/// CodeEditTextView lays out and draws only the visible lines; the gutter and the washes behind the text are views of their own that follow its line positions, so they never take part in selection or copy.
@MainActor
final class TextViewer: NSView {
    struct Content {
        var document: TextDocument
        /// nil shows plain text.
        var language: SyntaxLanguage?
        /// The look of a line, asked for whenever the line is drawn; nil draws it plain.
        var decoration: (Int) -> TextViewerDecoration? = { _ in nil }
        /// Syntax colours of a part of a line, for text whose colours come from elsewhere than `language`, such as a diff hunk coloured from both whole versions of its file; asked for whenever that part is drawn.
        var colours: (NSRange) -> [(range: NSRange, color: NSColor)] = { _ in [] }
        /// Drawn left of the text in place of plain line numbers when set, such as a diff's old and new numbers.
        var sideColumn: TextViewerSideColumn?
        /// Lines that only keep room of the given height for views the caller lays over the text, ascending; each holds `spacer` as its text.
        var spacers: [(line: Int, height: CGFloat)] = []
    }

    /// The text of a spacer line: the character that stands for an embedded object. A line without any character could not keep its height at the end of the text, and nobody searches for this one.
    static let spacer = "\u{FFFC}"

    /// Whether long lines go on in a row below instead of off to the right.
    var wrapsLines = false {
        didSet {
            guard wrapsLines != oldValue else { return }
            rewrap()
        }
    }
    /// The lines took other places without a new text, since the wrapping, the width or the height of spacers changed.
    var onRewrap: (() -> Void)?
    /// Where every line stands, also far from what is laid out.
    private(set) var linePositions = LinePositions(lineCount: 0, rowHeight: Theme.TextViewer.lineHeight)
    private let renderer = TextViewerRenderer()
    /// The selection as line and column ranges, after every change.
    var onSelectionChange: (([TextSelection]) -> Void)?
    /// The items of the context menu over the text, given the line under the pointer; Copy comes first by itself.
    var contextMenuItems: ((_ clickedLine: Int?) -> [NSMenuItem])?
    /// The range that a selection made from an offset stays in; nil leaves selections free.
    var selectionScope: ((_ offset: Int) -> NSRange)?
    /// Where the selection was started, by the last caret.
    var selectionStart: Int?
    /// The number of a line in the gutter where it is not the line's own, for VoiceOver.
    var numberOfLine: ((Int) -> Int?)?
    /// Goes to the line with a number in place of the viewer, where the gutter shows other numbers than those of the lines.
    var onGoToLine: ((_ number: Int) -> Void)?
    /// A line was brought to the middle of the view, for find or go to line.
    var onReveal: ((_ line: Int) -> Void)?
    /// Other lines are in view, or the same ones in another place; for views that stand over the text.
    var onLinesMoved: (() -> Void)?
    /// Where views of the caller lie over the text, across its whole width and in its coordinates; the pointer is theirs there.
    var coveredRects: [CGRect] = [] {
        didSet { if coveredRects != oldValue { textView.window?.invalidateCursorRects(for: textView) } }
    }
    /// `content` holds the edited text, for an editable viewer; an undo reports all it changed as one edit.
    var onTextChange: ((TextEdit) -> Void)?
    /// Esc in the text, once no find bar is left to close.
    var onCancel: (() -> Void)?
    /// The edit that `content` holds already while the text view has yet to finish it.
    private var unfinishedEdit: (edit: TextEdit, rewraps: Bool)?

    let textView: ViewerTextView
    let scroll = NSScrollView()
    let gutter = TextViewerGutter()
    let backdrop = TextViewerBackdrop()
    let findBar = TextViewerFindBar()
    private(set) lazy var findBarHeight = findBar.heightAnchor.constraint(equalToConstant: 0)
    private lazy var gutterWidth = gutter.widthAnchor.constraint(equalToConstant: Theme.TextViewer.lineNumberColumn)
    private lazy var gutterLeading = gutter.leadingAnchor.constraint(equalTo: leadingAnchor)
    private lazy var scrollTrailing = scroll.trailingAnchor.constraint(equalTo: trailingAnchor)
    private lazy var scrollTop = scroll.topAnchor.constraint(equalTo: findBar.bottomAnchor)
    /// Room between the find bar and the text for a header the caller lays there.
    var headerRoom: CGFloat = 0 { didSet { scrollTop.constant = headerRoom } }
    /// Room glass panels cover at the sides; the line washes run underneath, the numbers and the text keep beside them.
    var sideInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0) {
        didSet {
            gutterLeading.constant = sideInsets.leading
            scrollTrailing.constant = -sideInsets.trailing
            findBar.sideInsets = sideInsets
        }
    }
    private(set) var content: Content?
    var highlighting: TextViewerHighlighting?
    var find: TextFind?
    var currentMatch: Int?
    /// The viewer whose find bar searches this one too; nil for a viewer that stands alone.
    weak var findHost: TextViewer?
    /// The viewers the find bar searches together with this one.
    var searchedViewers: () -> [TextViewer] = { [] }
    /// Whether a line takes part in a search.
    var isSearched: (_ line: Int) -> Bool = { _ in true }
    /// The matches of all searched viewers from top to bottom, and the current one among them.
    var found: [FoundMatch] = []
    var currentFound: Int?
    /// Lines that belong to the selection of another viewer; marked like selected ones.
    var linesSelectedWith: (viewer: TextViewer, lines: IndexSet)? { didSet { backdrop.needsDisplay = true } }
    /// The text took or lost the focus.
    var onFocusChange: (() -> Void)?
    /// Off for a viewer that lies over another view, which shows wherever the text has no look of its own.
    var drawsGround = true
    /// Laid over the whole backdrop, so a viewer can stand apart from its neighbours, as the merge result does.
    var backdropWash: NSColor? { didSet { backdrop.needsDisplay = true } }

    init() {
        textView = ViewerTextView(string: "", font: Theme.mono, textColor: Theme.ink, lineHeightMultiplier: Self.lineHeightMultiplier, wrapLines: false, isEditable: false, isSelectable: true, letterSpacing: 1)
        // Scrolling stops at the last line; CodeEditTextView otherwise adds half a view of space below it.
        textView.overscrollAmount = 0
        super.init(frame: .zero)
        textView.viewer = self
        textView.delegate = self
        textView.addStorageDelegate(self)
        textView.layoutManager.renderDelegate = renderer
        textView.edgeInsets = HorizontalEdgeInsets(left: Theme.TextViewer.textInset, right: Theme.TextViewer.textInset)
        textView.selectionManager.highlightSelectedLine = false
        // The backdrop draws the selection.
        textView.selectionManager.selectionBackgroundColor = .clear
        textView.selectionManager.insertionPointColor = .clear
        textView.setAccessibilityIdentifier("textViewer.text")
        // Before the text view observes the same: at a new width the viewer hands over the lines' heights first, or the text view would lay out the lines in view with the old ones and move the text while it does.
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        gutter.viewer = self
        backdrop.viewer = self
        // A line scrolled partly out of view starts above the gutter and the backdrop; AppKit no longer clips drawing to a view's bounds by default, so its wash would cover what sits above the viewer, such as the file header.
        gutter.clipsToBounds = true
        backdrop.clipsToBounds = true
        findBar.viewer = self
        findBar.isHidden = true

        for view in [backdrop, gutter, scroll, findBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            findBar.topAnchor.constraint(equalTo: topAnchor),
            findBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            findBarHeight,
            gutter.topAnchor.constraint(equalTo: scroll.topAnchor),
            gutterLeading,
            gutter.bottomAnchor.constraint(equalTo: bottomAnchor),
            gutterWidth,
            scrollTop,
            scroll.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            scrollTrailing,
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            backdrop.topAnchor.constraint(equalTo: scroll.topAnchor),
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged), name: TextSelectionManager.selectionChangedNotification, object: textView.selectionManager)
        NotificationCenter.default.addObserver(self, selector: #selector(finishEdit), name: TextView.textDidChangeNotification, object: textView)
        for name in [NSNotification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(finishEdit), name: name, object: textView.undoManager)
        }
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    /// CodeEditTextView sets a line's height from the font times this factor.
    private static var lineHeightMultiplier: CGFloat {
        let font = Theme.mono
        return Theme.TextViewer.lineHeight / (font.ascender - font.descender + font.leading)
    }

    /// ⌘F, ⌘G, ⇧⌘G and ⌘L belong to the viewer while its text or find bar has the focus; elsewhere ⌘F stays the commit search.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if extendSelection(with: event) { return true }
        guard window?.firstResponder === textView || findBar.hasFocus else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let host = findHost ?? self
        switch (event.charactersIgnoringModifiers?.lowercased(), flags) {
        case ("f", .command):
            host.showFindBar(.find)
        case ("g", .command):
            host.findNext(forward: true)
        case ("g", [.command, .shift]):
            host.findNext(forward: false)
        case ("l", .command):
            host.showFindBar(.goToLine)
        default:
            return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// Shift with the arrow keys, Home, End, Page Up or Page Down extends or shrinks the selection, with Option by words and Command to the end of the line or text, as in a native text view. CodeEditTextView reads no keys while the text is read-only, so the viewer runs the move itself. Key equivalents reach the viewer before the text's own key handling, read-only or editable.
    private func extendSelection(with event: NSEvent) -> Bool {
        guard window?.firstResponder === textView, event.modifierFlags.contains(.shift), Self.selectionKeys.contains(Int(event.keyCode)) else { return false }
        textView.interpretKeyEvents([event])
        return true
    }

    private static let selectionKeys: Set<Int> = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown]

    // MARK: Content

    /// Shows a new text; selection, find and highlighting start over, and the view goes back to the top left.
    func show(_ content: Content) {
        self.content = content
        highlighting?.cancel()
        highlighting = nil
        find = nil
        currentMatch = nil
        found = []
        currentFound = nil
        linesSelectedWith = nil
        selectionStart = nil
        renderer.colours = { [weak self] range in self?.highlighting?.colours(in: range) ?? content.colours(range) }
        gutterWidth.constant = content.sideColumn?.width ?? Theme.TextViewer.lineNumberColumn
        // Unlike assigning `string`, which inserts line by line, this lays out the lines of a long text in one pass.
        textView.setText(content.document.text)
        // A new text starts with one row for every line.
        linePositions = LinePositions(lineCount: content.document.lineCount, rowHeight: Theme.TextViewer.lineHeight)
        placeLines(of: content.document)
        textView.selectionManager.setSelectedRanges([])
        textView.layoutManager.setNeedsLayout()
        textView.needsLayout = true
        highlighting = content.language.map { TextViewerHighlighting(viewer: self, document: content.document, language: $0) }
        if !findBar.isHidden { findBar.searchAgain() }
        gutter.contentReplaced()
        refresh()
    }

    static func range(of columns: Range<Int>, inLine line: Int, of document: TextDocument) -> NSRange {
        let lineRange = document.range(ofLine: line)
        let start = min(columns.lowerBound, lineRange.length)
        let end = min(columns.upperBound, lineRange.length)
        return NSRange(location: lineRange.location + start, length: max(0, end - start))
    }

    /// Lets the text be typed into.
    var isEditable: Bool {
        get { textView.isEditable }
        set {
            textView.isEditable = newValue
            textView.selectionManager.insertionPointColor = newValue ? Theme.ink : .clear
        }
    }

    /// Draws the shown text, which `content` must hold too, with other decorations; the caret, the selection and the scroll position stay.
    func redecorate(with content: Content) {
        self.content = content
        refresh()
    }

    /// Height of the whole text, for a viewer that grows with its content.
    var contentHeight: CGFloat { linePositions.height }

    // MARK: Wrapping

    /// The width there is for the lines now, which `linePositions` follow; nil without wrapping and while the view has no room yet.
    private var availableWrapWidth: CGFloat? {
        guard wrapsLines else { return nil }
        let width = textView.textViewportSize().width - 2 * Theme.TextViewer.textInset
        // In a view still being laid out every character would take a row.
        return width > 2 * Theme.TextViewer.lineHeight ? width : nil
    }

    /// CodeEditTextView knows a wrapped line's height only once the line was in view; every line takes its counted height at once instead, so the text's height and the place of each line are right from the start and scrolling never shifts them.
    private func placeLines(of document: TextDocument) {
        let before = linePositions
        linePositions = countedPositions(of: document)
        renderSpacers(of: document)
        // Before the new width, at which the text view may lay lines out at once.
        if linePositions != before { textView.layoutManager.takeHeights(from: linePositions, replacing: before) }
        passOnWrapping()
        fitFrame()
    }

    private func countedPositions(of document: TextDocument) -> LinePositions {
        let positions = availableWrapWidth.map { LinePositions(document, wrappedAt: $0) } ?? LinePositions(lineCount: document.lineCount, rowHeight: Theme.TextViewer.lineHeight)
        return positions.with(spacers: content?.spacers ?? [])
    }

    private func passOnWrapping() {
        let wraps = linePositions.wrapWidth != nil
        if textView.wrapLines != wraps { textView.wrapLines = wraps }
    }

    private func fitFrame() {
        scroll.hasHorizontalScroller = linePositions.wrapWidth == nil
        textView.updateFrameIfNeeded()
    }

    private func renderSpacers(of document: TextDocument) {
        // Without spacers the renderer keeps no copy of the text, which every edit would have to duplicate.
        guard content?.spacers.isEmpty == false else { return renderer.spacerHeight = { _ in nil } }
        renderer.spacerHeight = { [linePositions] offset in
            let line = document.line(atOffset: offset)
            return linePositions.isSpacer(line) ? linePositions.height(ofLine: line) : nil
        }
    }

    /// Wraps the shown text anew once the wrapping or the width changed; what is at the top of the view stays there.
    private func rewrap() {
        guard let document = content?.document else { return }
        guard availableWrapWidth != linePositions.wrapWidth else { return }
        keepingTop { placeLines(of: document) }
    }

    /// Gives the same spacers other heights. This happens on every step of a scroll while a side of a diff waits for the other, so it costs what the spacers do, however long the text is.
    func resize(spacers: [(line: Int, height: CGFloat)]) {
        guard let document = content?.document else { return }
        content?.spacers = spacers
        let before = linePositions
        let after = before.with(spacers: spacers)
        guard after != before else { return }
        keepingTop {
            linePositions = after
            renderSpacers(of: document)
            textView.layoutManager.takeHeights(ofSpacers: spacers)
            textView.updateFrameIfNeeded()
            textView.needsLayout = true
        }
    }

    private func keepingTop(_ place: () -> Void) {
        let top = linePositions.place(at: topOffset)
        place()
        scrollText(to: linePositions.y(of: top))
        refresh()
        onRewrap?()
    }

    @objc private func resized() { rewrap() }

    // MARK: Following the text

    @objc private func scrolled() {
        // The room also changes with the scroll view's insets, which move its bounds alone.
        rewrap()
        refresh()
    }

    func refresh() {
        gutter.contentMoved()
        backdrop.needsDisplay = true
        highlighting?.highlightVisibleLines()
        onLinesMoved?()
    }

    /// The lines in view with their top and height in this view's coordinates; only the visible part of the text is laid out, so this is what the gutter and the washes draw.
    func visibleLines() -> [TextViewerLine] {
        guard let layoutManager = textView.layoutManager, let document = content?.document else { return [] }
        let visible = textView.visibleRect
        var result: [TextViewerLine] = []
        // While the scroll view rubber-bands past either end, the visible rect reaches outside the text, where the lookup finds no line.
        let textHeight = max(textView.frame.height - 1, 0)
        let y = min(max(visible.minY, 0), textHeight)
        // Walks by index from the first line in view: a lookup by position at the next line's top can answer with the same line again when a line is a fraction of a point taller than the rest, as one with an emoji from a fallback font.
        guard let first = layoutManager.textLineForPosition(y) else { return [] }
        var index = first.index
        while let position = layoutManager.textLineForIndex(index), position.yPos < visible.maxY {
            let top = convert(NSPoint(x: 0, y: position.yPos), from: textView).y
            let lineEnd = NSMaxRange(document.range(ofLine: index))
            let rowsInView = position.data.lineFragments.linesStartingAt(max(visible.minY - position.yPos, 0), until: visible.maxY - position.yPos)
            let rows: [TextViewerRow] = rowsInView.map { fragment in
                let start = position.range.location + fragment.range.location
                // The last fragment holds the line break, which is no part of the line's range.
                let end = min(start + fragment.range.length, lineEnd)
                return TextViewerRow(range: NSRange(location: start, length: max(end - start, 0)), y: top + fragment.yPos, height: fragment.height, endsLine: end == lineEnd, fragment: fragment.data)
            }
            result.append(TextViewerLine(line: position.index, y: top, height: position.height, rows: rows))
            index += 1
        }
        return result
    }

    /// The range of lines in view, for highlighting ahead of scrolling.
    var visibleLineRange: ClosedRange<Int>? {
        let lines = visibleLines()
        guard let first = lines.first?.line, let last = lines.last?.line else { return nil }
        return first...last
    }

    /// Where the character at `offset` starts in `row`, in this view's coordinates; the end of the row for the offset after its last character.
    func x(of offset: Int, in row: TextViewerRow) -> CGFloat? {
        guard let layoutManager = textView.layoutManager, let text = content?.document.text as NSString? else { return nil }
        // A joined emoji starts where its first part does.
        let start = offset < NSMaxRange(row.range) ? text.rangeOfComposedCharacterSequence(at: offset).location : offset
        let x = layoutManager.edgeInsets.left + layoutManager.characterXPosition(in: row.fragment, for: start - row.range.location)
        return convert(NSPoint(x: x, y: 0), from: textView).x
    }

    /// The rectangles a character range covers in `rows`, one for each row it reaches, in this view's coordinates.
    func rects(of range: NSRange, in rows: [TextViewerRow]) -> [CGRect] {
        rows.compactMap { row in
            let part = NSIntersectionRange(range, row.range)
            guard part.length > 0, let start = x(of: part.location, in: row), let end = x(of: NSMaxRange(part), in: row) else { return nil }
            return CGRect(x: start, y: row.y, width: max(end - start, 0), height: row.height)
        }
    }

    /// Draws the text in view again, in other `colours`.
    func redrawText() {
        textView.needsDisplay = true
    }
}

// MARK: - Editing

extension TextViewer: @preconcurrency TextViewDelegate {
    /// Line breaks other than LF would make lines in the text view that the document does not count; a paste comes with its own turned into LF.
    func textView(_ textView: TextView, shouldReplaceContentsIn range: NSRange, with string: String) -> Bool {
        !TextDocument.hasForeignLineBreaks(string)
    }
}

extension TextViewer: @preconcurrency NSTextStorageDelegate {
    /// Takes an edit over into the document and what follows from it. The storage reports the pieces of an undo or of several carets together, at the point where the layout manager counts the same lines, so the document and the laid out lines always belong together.
    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters), content != nil else { return }
        let text = textStorage.mutableString
        // Half a character is no text of its own.
        var (start, end) = (editedRange.location, editedRange.max)
        if start > 0, start < text.length, UTF16.isTrailSurrogate(text.character(at: start)) { start -= 1 }
        if end < text.length, UTF16.isTrailSurrogate(text.character(at: end)) { end += 1 }
        let edit = content!.document.replace(NSRange(location: start, length: end - start - delta), with: text.substring(with: NSRange(location: start, length: end - start)))
        let rewraps = availableWrapWidth != linePositions.wrapWidth
        linePositions = rewraps ? countedPositions(of: content!.document) : linePositions.replacing(edit.oldLines, with: edit.newLines, of: content!.document)
        // At once: the text view must not wrap a line that got too long for it.
        passOnWrapping()
        highlighting?.textChanged(by: edit)
        unfinishedEdit = (edit, rewraps)
    }
}

private extension TextViewer {
    /// The text view has taken over the lines of an edit: places them, reports the edit, then brings the caret into view. While an undo goes through its pieces the storage has not reported it yet.
    @objc func finishEdit() {
        guard let (edit, rewraps) = unfinishedEdit, let document = content?.document else { return }
        unfinishedEdit = nil
        textView.layoutManager.takeHeights(ofLines: rewraps ? 0..<document.lineCount : edit.newLines, from: linePositions)
        fitFrame()
        if !findBar.isHidden { searchEditedText() }
        onTextChange?(edit)
        refresh()
        selectionChanged()
    }
}

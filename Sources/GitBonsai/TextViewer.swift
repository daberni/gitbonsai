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
        /// Looks of single lines by their index; lines without an entry are drawn plain.
        var decorations: [Int: TextViewerDecoration] = [:]
        /// Drawn left of the text in place of plain line numbers when set, such as a diff's old and new numbers.
        var sideColumn: TextViewerSideColumn?
    }

    /// Where a viewer sits: on its own, as tall as its text in a stack of files, or as one hunk of a diff whose surroundings scroll it both ways.
    enum Placement {
        case standalone
        case nested
        /// Selectable, without its own scrollers or find bar; the caller sets the sideways offset so all hunks move together.
        case hunk
    }

    /// Where long lines go on in a row below.
    enum Wrapping: Equatable {
        /// Nowhere: the text scrolls sideways.
        case none
        /// At the width the view has.
        case view
        /// In a view this wide, for a caller that needs the height before the view takes that width.
        case width(CGFloat)
        /// Where the caller counted, who needs the height before there is a view.
        case counted(LinePositions)
    }

    var wrapping = Wrapping.none {
        didSet {
            guard wrapping != oldValue else { return }
            scroll.hasHorizontalScroller = wrapping == .none && placement != .hunk
            rewrap()
        }
    }
    /// The lines took other places without a new text, since the wrapping or the width changed.
    var onRewrap: (() -> Void)?
    /// Where every line stands, also far from what is laid out.
    private(set) var linePositions = LinePositions(lineCount: 0, rowHeight: Theme.TextViewer.lineHeight)
    private let rowRenderer = WrappedRowRenderer()
    /// The selection as line and column ranges, after every change.
    var onSelectionChange: (([TextSelection]) -> Void)?
    /// The items of the context menu over the text, given the line under the pointer; Copy comes first by itself.
    var contextMenuItems: ((_ clickedLine: Int?) -> [NSMenuItem])?
    /// The text is at least this wide, so viewers that scroll sideways together reach equally far.
    var minimumTextWidth: CGFloat = 0
    /// The text after every edit, for an editable viewer; the caller answers with `follow(_:)`.
    var onTextChange: ((String) -> Void)?
    let placement: Placement

    let textView: ViewerTextView
    let scroll: NSScrollView
    let gutter = TextViewerGutter()
    let backdrop = TextViewerBackdrop()
    let findBar = TextViewerFindBar()
    private(set) var findBarHeight: NSLayoutConstraint?
    private var gutterWidth: NSLayoutConstraint?
    private var gutterLeading: NSLayoutConstraint?
    private var scrollTrailing: NSLayoutConstraint?
    /// Room glass panels cover at the sides; the line washes run underneath, the numbers and the text keep beside them.
    var sideInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0) {
        didSet {
            gutterLeading?.constant = sideInsets.leading
            scrollTrailing?.constant = -sideInsets.trailing
        }
    }
    private(set) var content: Content?
    var highlighting: TextViewerHighlighting?
    var find: TextFind?
    var currentMatch: Int?
    /// Laid over the whole backdrop, so a viewer can stand apart from its neighbours, as the merge result does.
    var backdropWash: NSColor? { didSet { backdrop.needsDisplay = true } }
    /// Fills the line of a bare caret, for an editable viewer.
    var caretLineWash: NSColor? { didSet { backdrop.needsDisplay = true } }

    /// `.nested` passes vertical scrolling on to an enclosing scroll view, for a viewer that is as tall as its text inside a stack of files; `.hunk` passes on all scrolling.
    init(placement: Placement = .standalone) {
        self.placement = placement
        textView = ViewerTextView(string: "", font: Theme.mono, textColor: Theme.ink, lineHeightMultiplier: Self.lineHeightMultiplier, wrapLines: false, isEditable: false, isSelectable: true, letterSpacing: 1)
        // Scrolling stops at the last line; CodeEditTextView otherwise adds half a view of space below it.
        textView.overscrollAmount = 0
        scroll = switch placement {
        case .standalone: InsetScrollView()
        case .nested: NestedScrollView()
        case .hunk: PassingScrollView()
        }
        super.init(frame: .zero)
        if placement == .hunk { scroll.contentView = HunkClipView() }
        textView.viewer = self
        textView.delegate = self
        textView.layoutManager.renderDelegate = rowRenderer
        textView.edgeInsets = HorizontalEdgeInsets(left: 0, right: Theme.TextViewer.textInset)
        textView.selectionManager.highlightSelectedLine = false
        // The backdrop draws the selection: CodeEditTextView ends a selected line's fill at a text width it never measures (see `fitWidth`).
        textView.selectionManager.selectionBackgroundColor = .clear
        textView.selectionManager.insertionPointColor = .clear
        // CodeEditTextView fills the line of a caret even with `highlightSelectedLine` off.
        textView.selectionManager.selectedLineBackgroundColor = .clear
        textView.setAccessibilityIdentifier("textViewer.text")
        let click = NSClickGestureRecognizer(target: self, action: #selector(clicked))
        click.delaysPrimaryMouseButtonEvents = false
        textView.addGestureRecognizer(click)
        // Before the text view observes the same: at a new width the viewer hands over the lines' heights first, or the text view would lay out the lines in view with the old ones and move the text while it does.
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        scroll.documentView = textView
        scroll.hasVerticalScroller = placement == .standalone
        scroll.hasHorizontalScroller = placement != .hunk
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
        arrangeViews()
        NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged), name: TextSelectionManager.selectionChangedNotification, object: textView.selectionManager)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    private func arrangeViews() {
        for view in [backdrop, gutter, scroll, findBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let findBarHeight = findBar.heightAnchor.constraint(equalToConstant: 0)
        let gutterWidth = gutter.widthAnchor.constraint(equalToConstant: Theme.TextViewer.lineNumberColumn)
        self.findBarHeight = findBarHeight
        self.gutterWidth = gutterWidth
        let gutterLeading = gutter.leadingAnchor.constraint(equalTo: leadingAnchor)
        let scrollTrailing = scroll.trailingAnchor.constraint(equalTo: trailingAnchor)
        self.gutterLeading = gutterLeading
        self.scrollTrailing = scrollTrailing
        NSLayoutConstraint.activate([
            findBar.topAnchor.constraint(equalTo: topAnchor),
            findBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            findBarHeight,
            gutter.topAnchor.constraint(equalTo: findBar.bottomAnchor),
            gutterLeading,
            gutter.bottomAnchor.constraint(equalTo: bottomAnchor),
            gutterWidth,
            scroll.topAnchor.constraint(equalTo: findBar.bottomAnchor),
            // The text keeps its distance from the gutter here and not as its own left inset: CodeEditTextView finds no character in that inset, so a drag over the gutter would stop changing the selection.
            scroll.leadingAnchor.constraint(equalTo: gutter.trailingAnchor, constant: Theme.TextViewer.textInset),
            scrollTrailing,
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            backdrop.topAnchor.constraint(equalTo: findBar.bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    /// CodeEditTextView sets a line's height from the font times this factor.
    private static var lineHeightMultiplier: CGFloat {
        let font = Theme.mono
        return Theme.TextViewer.lineHeight / (font.ascender - font.descender + font.leading)
    }

    /// CodeEditTextView passes a click into read-only text up the responder chain without taking the focus; taking it here gives ⌘C and the viewer's keys their target, and keeps the click from the views around.
    override func mouseDown(with event: NSEvent) {
        guard !isEditable else { return super.mouseDown(with: event) }
        window?.makeFirstResponder(textView)
    }

    /// ⌘F, ⌘G, ⇧⌘G and ⌘L belong to the viewer while its text or find bar has the focus; elsewhere ⌘F stays the commit search.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if extendSelection(with: event) { return true }
        guard placement != .hunk, window?.firstResponder === textView || findBar.hasFocus else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch (event.charactersIgnoringModifiers?.lowercased(), flags) {
        case ("f", .command):
            showFindBar(.find)
        case ("g", .command):
            findNext(forward: true)
        case ("g", [.command, .shift]):
            findNext(forward: false)
        case ("l", .command):
            showFindBar(.goToLine)
        default:
            return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// Shift with the arrow keys, Home, End, Page Up or Page Down extends or shrinks the selection, with Option by words and Command to the end of the line or text, as in a native text view. CodeEditTextView reads no keys while the text is read-only, and after such a move it scrolls to its whole selection, which for one across long lines lands at the end of the text; the viewer runs the move itself and brings only the end that moved into view. Key equivalents reach the viewer before the text's own key handling, read-only or editable.
    private func extendSelection(with event: NSEvent) -> Bool {
        guard window?.firstResponder === textView, event.modifierFlags.contains(.shift), Self.selectionKeys.contains(Int(event.keyCode)) else { return false }
        let before = textView.selectionManager.textSelections.first?.range
        let origin = scroll.contentView.bounds.origin
        textView.interpretKeyEvents([event])
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
        guard let before, let after = textView.selectionManager.textSelections.first?.range else { return true }
        let movedEnd = after.location != before.location ? after.location : after.max
        guard let rect = textView.layoutManager.rectForOffset(movedEnd) else { return true }
        textView.scrollToVisible(rect)
        // A hunk's text never scrolls vertically; the diff around it does, and only that way, since it reaches under the panels beside it.
        guard placement == .hunk, let stack = superview?.superview else { return true }
        let line = textView.convert(rect, to: stack)
        stack.scrollToVisible(CGRect(x: stack.visibleRect.midX, y: line.minY, width: 1, height: line.height))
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
        gutterWidth?.constant = content.sideColumn?.width ?? Theme.TextViewer.lineNumberColumn
        textView.string = content.document.text
        // A new text starts with one row for every line.
        linePositions = LinePositions(lineCount: content.document.lineCount, rowHeight: Theme.TextViewer.lineHeight)
        placeLines(of: content.document)
        applyStruckMarks(content)
        textView.selectionManager.setSelectedRanges([])
        textView.layoutManager.setNeedsLayout()
        textView.needsLayout = true
        highlighting = TextViewerHighlighting(viewer: self, document: content.document, language: content.language)
        if !findBar.isHidden { findBar.searchAgain() }
        refresh()
    }

    /// Word diff marks that belong to one side only are struck through, in the text itself so the line keeps its width.
    private func applyStruckMarks(_ content: Content) {
        guard let storage = textView.textStorage else { return }
        let struck = content.decorations.flatMap { line, decoration in
            decoration.marks.filter(\.struck).map { mark in Self.range(of: mark.columns, inLine: line, of: content.document) }
        }
        guard !struck.isEmpty else { return }
        storage.beginEditing()
        for range in struck { storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
        storage.endEditing()
    }

    static func range(of columns: Range<Int>, inLine line: Int, of document: TextDocument) -> NSRange {
        let lineRange = document.range(ofLine: line)
        let start = min(columns.lowerBound, lineRange.length)
        let end = min(columns.upperBound, lineRange.length)
        return NSRange(location: lineRange.location + start, length: max(0, end - start))
    }

    /// Lets the text be typed into; the context menu then offers the library's Cut, Copy and Paste.
    var isEditable: Bool {
        get { textView.isEditable }
        set {
            textView.isEditable = newValue
            textView.selectionManager.insertionPointColor = newValue ? Theme.ink : .clear
        }
    }

    /// Takes new decorations for a text the user just edited, keeping the caret, the selection and the scroll position; `content` must hold the text as it is now.
    func follow(_ content: Content) {
        guard content.document.text == textView.string else { return show(content) }
        self.content = content
        highlighting?.cancel()
        highlighting = TextViewerHighlighting(viewer: self, document: content.document, language: content.language)
        placeLines(of: content.document)
        refresh()
    }

    /// Height of the whole text, for a viewer that grows with its content.
    var contentHeight: CGFloat { linePositions.height }

    // MARK: Wrapping

    /// The width there is for the lines now, which `linePositions` follow; nil without wrapping and while the view has no room yet.
    private var availableWrapWidth: CGFloat? {
        switch wrapping {
        case .none: return nil
        case .counted(let positions): return positions.wrapWidth
        case .view: return Self.wrapWidth(inRoom: scroll.contentSize.width)
        case .width(let width): return Self.wrapWidth(inRoom: width - (gutterWidth?.constant ?? 0) - Theme.TextViewer.textInset)
        }
    }

    /// The width lines wrap at where the text has `room` between its start and the edge it keeps its inset from; nil while a view that is still being laid out has no room for the widest character, at which CodeEditTextView 0.12.1 would never stop breaking.
    static func wrapWidth(inRoom room: CGFloat) -> CGFloat? {
        let width = (room - Theme.TextViewer.textInset).rounded(.down)
        return width > 2 * Theme.TextViewer.lineHeight ? width : nil
    }

    /// CodeEditTextView knows a wrapped line's height only once the line was in view; every line takes its counted height at once instead, so the text's height and the place of each line are right from the start and scrolling never shifts them.
    private func placeLines(of document: TextDocument) {
        let before = linePositions
        linePositions = switch (wrapping, availableWrapWidth) {
        case (.counted(let positions), _): positions
        case (_, let width?): LinePositions(document, wrappedAt: width)
        case (_, nil): LinePositions(lineCount: document.lineCount, rowHeight: Theme.TextViewer.lineHeight)
        }
        // Before the new width, at which the text view may lay lines out at once.
        if linePositions != before { textView.layoutManager.takeHeights(from: linePositions, replacing: before) }
        let wrapWidth = linePositions.wrapWidth
        if textView.wrapLines != (wrapWidth != nil) { textView.wrapLines = wrapWidth != nil }
        if let wrapWidth { fitInsets(toWrapWidth: wrapWidth) } else { fitWidth(to: document) }
        textView.updateFrameIfNeeded()
    }

    /// CodeEditTextView wraps at the width of the scroll view less the insets, so the right inset takes what the wrapped text leaves free.
    private func fitInsets(toWrapWidth width: CGFloat) {
        let insets = HorizontalEdgeInsets(left: 0, right: scroll.contentSize.width - width)
        if textView.edgeInsets != insets { textView.edgeInsets = insets }
    }

    /// Wraps the shown text anew once the wrapping or the width changed; what is at the top of the view stays there.
    private func rewrap() {
        guard let document = content?.document else { return }
        guard availableWrapWidth != linePositions.wrapWidth else {
            if let wrapWidth = linePositions.wrapWidth { fitInsets(toWrapWidth: wrapWidth) }
            return
        }
        let top = linePositions.place(at: topOffset)
        placeLines(of: document)
        if placement != .hunk { scrollText(to: linePositions.y(of: top)) }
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
        gutter.needsDisplay = true
        backdrop.needsDisplay = true
        highlighting?.highlightVisibleLines()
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
            let rows: [TextViewerRow] = position.data.lineFragments.map { fragment in
                let start = position.range.location + fragment.range.location
                // The last fragment holds the line break, which is no part of the line's range.
                let end = min(start + fragment.range.length, lineEnd)
                return TextViewerRow(range: NSRange(location: start, length: max(end - start, 0)), y: top + fragment.yPos, height: fragment.height, fragment: fragment.data)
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

    /// CodeEditTextView 0.12.1 never records its widest line, so the text view would stay as wide as the view and not scroll sideways; the longest line's width goes into the right inset instead, which the text view adds to its width.
    private func fitWidth(to document: TextDocument) {
        let text = document.text as NSString
        let longest = (0..<document.lineCount).map { document.range(ofLine: $0) }.max { $0.length < $1.length }
        let longestWidth = longest.map { NSAttributedString(string: text.substring(with: $0), attributes: textView.typingAttributes).size().width.rounded(.up) } ?? 0
        let width = max(longestWidth, minimumTextWidth)
        textView.edgeInsets = HorizontalEdgeInsets(left: 0, right: Theme.TextViewer.textInset + width)
    }

    /// The width of the longest of `lines` as the viewer lays it out, for callers that line up several viewers.
    static func textWidth(ofLongest lines: [String]) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.mono]
        let longest = lines.max { $0.utf16.count < $1.utf16.count } ?? ""
        return NSAttributedString(string: longest, attributes: attributes).size().width.rounded(.up)
    }

    /// Colours stretches of lines given in UTF-16 columns, for text whose colours come from elsewhere, such as a diff hunk coloured from both whole versions of its file.
    func colour(_ stretches: [(line: Int, columns: Range<Int>, color: NSColor)]) {
        guard let storage = textView.textStorage, let document = content?.document, !stretches.isEmpty else { return }
        storage.beginEditing()
        for stretch in stretches where stretch.line < document.lineCount {
            let range = Self.range(of: stretch.columns, inLine: stretch.line, of: document)
            guard NSMaxRange(range) <= storage.length else { continue }
            storage.addAttribute(.foregroundColor, value: stretch.color, range: range)
        }
        storage.endEditing()
        textView.needsDisplay = true
    }

    /// The sideways offset of the text, set by the caller of hunk viewers.
    var sidewaysOffset: CGFloat {
        get { scroll.contentView.bounds.minX }
        set {
            guard scroll.contentView.bounds.minX != newValue else { return }
            scroll.contentView.scroll(to: NSPoint(x: newValue, y: 0))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
}

extension TextViewer: @preconcurrency TextViewDelegate {
    func textView(_ textView: TextView, didReplaceContentsIn range: NSRange, with string: String) {
        onTextChange?(textView.string)
    }
}

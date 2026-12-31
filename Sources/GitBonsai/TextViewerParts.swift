import GitBonsaiCore
import AppKit
import CodeEditTextView
import TextViewerModel

/// The text itself: CodeEditTextView with the viewer's keys for find and go to line while it has the focus.
final class ViewerTextView: TextView {
    weak var viewer: TextViewer?

    /// The text takes the focus on a click, so ⌘F, ⌘G and ⌘L reach the viewer.
    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        focusChanged()
        let accepted = super.becomeFirstResponder()
        // The library removes the caret with the focus and brings it back only once it moves.
        selectionManager.setSelectedRanges(selectionManager.textSelections.map(\.range))
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        focusChanged()
        return super.resignFirstResponder()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        viewer?.colorCaret()
    }

    private func focusChanged() {
        viewer?.backdrop.needsDisplay = true
        viewer?.onFocusChange?()
    }

    /// Plain text without colours, so a paste into an editor takes the code alone.
    override func copy(_ sender: AnyObject) {
        guard let viewer, !viewer.selectedText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(viewer.selectedText, forType: .string)
    }

    /// Without a selection the library would delete the character before the caret.
    override func cut(_ sender: AnyObject) {
        guard let viewer, viewer.isEditable, !viewer.selectedText.isEmpty else { return }
        super.cut(sender)
    }

    override func paste(_ sender: AnyObject) {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        insertText(TextDocument.withLineFeeds(text))
    }

    /// Cut and Paste where the text can be edited, Copy, and what the caller adds, in place of the library's menu, which is not localized; its `menu(for:)` cannot be overridden.
    override func rightMouseDown(with event: NSEvent) {
        guard let viewer else { return }
        let offset = offset(at: convert(event.locationInWindow, from: nil))
        let line = offset.flatMap { viewer.content?.document.line(atOffset: $0) }
        NSMenu.popUpContextMenu(contextMenu(of: viewer, clickedLine: line), with: event, for: self)
    }

    /// The character at a point; in the padding before the text the first one of the row.
    func offset(at point: NSPoint) -> Int? {
        layoutManager.textOffsetAtPoint(NSPoint(x: max(point.x, 0), y: point.y))
    }

    private func contextMenu(of viewer: TextViewer, clickedLine: Int?) -> NSMenu {
        let menu = NSMenu()
        if viewer.isEditable { menu.addItem(withTitle: String(localized: "menu.edit.cut", defaultValue: "Cut", bundle: .module), action: #selector(cut(_:)), keyEquivalent: "x").target = self }
        menu.addItem(withTitle: String(localized: "menu.edit.copy", defaultValue: "Copy", bundle: .module), action: #selector(copy(_:)), keyEquivalent: "c").target = self
        if viewer.isEditable { menu.addItem(withTitle: String(localized: "menu.edit.paste", defaultValue: "Paste", bundle: .module), action: #selector(paste(_:)), keyEquivalent: "v").target = self }
        let extra = viewer.contextMenuItems?(clickedLine) ?? []
        if !extra.isEmpty {
            menu.addItem(.separator())
            extra.forEach(menu.addItem)
        }
        return menu
    }

    override func cancelOperation(_ sender: Any?) {
        guard let host = viewer?.findHost ?? viewer else { return super.cancelOperation(sender) }
        if !host.findBar.isHidden { return host.hideFindBar() }
        if let onCancel = host.onCancel { onCancel() } else { super.cancelOperation(sender) }
    }

    /// The library claims everything in view for the text cursor, also under the views that lie over the text.
    override func addCursorRect(_ rect: NSRect, cursor: NSCursor) {
        var top = rect.minY
        for covered in (viewer?.coveredRects ?? []).sorted(by: { $0.minY < $1.minY }) where covered.maxY > top && covered.minY < rect.maxY {
            if covered.minY > top { super.addCursorRect(NSRect(x: rect.minX, y: top, width: rect.width, height: covered.minY - top), cursor: cursor) }
            top = covered.maxY
        }
        if top < rect.maxY { super.addCursorRect(NSRect(x: rect.minX, y: top, width: rect.width, height: rect.maxY - top), cursor: cursor) }
    }

    // MARK: Accessibility

    /// What VoiceOver calls the text.
    var label = String(localized: "files.viewer.accessibility.label", defaultValue: "File text", bundle: .module, comment: "Accessibility label of the text viewer")

    override func accessibilityLabel() -> String? { label }

    /// The line with the caret, which VoiceOver reads with the text.
    override func accessibilityValueDescription() -> String? {
        guard let viewer, let line = viewer.selections.first?.start.line else { return nil }
        let number = viewer.numberOfLine.map { $0(line) } ?? line + 1
        guard let number else { return nil }
        return String(localized: "files.viewer.accessibility.line", defaultValue: "Line \(number)", bundle: .module, comment: "Accessibility description of the line with the caret")
    }
}

/// Line numbers or the caller's side column, outside the scroll view so they stay in place sideways and are never selected or copied.
final class TextViewerGutter: NSView {
    weak var viewer: TextViewer?
    override var isFlipped: Bool { true }

    private var hover: ListHover?
    private var hovered: TextViewerSideTarget? {
        didSet {
            guard hovered?.lines != oldValue?.lines else { return }
            toolTip = hovered?.toolTip
            needsDisplay = true
        }
    }

    init() {
        super.init(frame: .zero)
        let hover = ListHover(view: self, cursorUpdate: true)
        self.hover = hover
        hover.onChange = { [weak self] point in
            guard let self else { return }
            hovered = point.flatMap(target(at:))
            // Beside its targets the gutter has no cursor of its own.
            if point != nil { LinkCursor.set(overLink: hovered?.onClick != nil) }
        }
    }

    required init?(coder: NSCoder) { nil }

    /// The text moved under a pointer that may stand still.
    func contentMoved() {
        needsDisplay = true
        hover?.refresh()
    }

    /// Another text or column: what was under the pointer is gone.
    func contentReplaced() {
        hovered = nil
        contentMoved()
    }

    private func target(at point: NSPoint) -> TextViewerSideTarget? {
        guard let viewer, let side = viewer.content?.sideColumn else { return nil }
        let y = viewer.convert(point, from: self).y
        guard let row = viewer.visibleLines().first(where: { y >= $0.y && y < $0.y + $0.height }) else { return nil }
        return side.target(line: row.line, x: point.x)
    }

    /// Like the lists of the app, its targets take the click that brings the window to the front.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        event.flatMap { target(at: convert($0.locationInWindow, from: nil)) }?.onClick != nil
    }

    override func mouseDown(with event: NSEvent) {
        guard target(at: convert(event.locationInWindow, from: nil))?.onClick == nil else { return }
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard event.clickCount == 1, let onClick = target(at: convert(event.locationInWindow, from: nil))?.onClick else { return super.mouseUp(with: event) }
        onClick()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let items = target(at: convert(event.locationInWindow, from: nil))?.menuItems(), !items.isEmpty else { return super.menu(for: event) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        items.forEach(menu.addItem)
        return menu
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let viewer else { return }
        if viewer.drawsGround {
            Theme.surface1.setFill()
            bounds.fill()
        }
        guard let content = viewer.content else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.mono, .foregroundColor: Theme.inkFaint]
        let textTop = (Theme.TextViewer.lineHeight - ceil(Theme.mono.ascender - Theme.mono.descender + Theme.mono.leading)) / 2
        for row in viewer.visibleLines() {
            let rect = CGRect(x: 0, y: convert(NSPoint(x: 0, y: row.y), from: viewer).y, width: bounds.width, height: row.height)
            guard rect.intersects(dirtyRect) else { continue }
            if let wash = content.decoration(row.line)?.gutterWash {
                wash.setFill()
                rect.fill()
            }
            if let hovered, hovered.lines.contains(row.line) {
                Theme.ink.withAlphaComponent(Theme.Wash.hover).setFill()
                CGRect(x: rect.minX, y: rect.minY, width: hovered.width, height: rect.height).fill(using: .sourceOver)
            }
            let decoration = content.decoration(row.line)
            for (colour, y) in [(decoration?.ruleAbove, rect.minY), (decoration?.ruleBelow, rect.maxY)] {
                guard let colour else { continue }
                colour.setFill()
                CGRect(x: rect.minX, y: y - Theme.Stroke.hairline / 2, width: rect.width, height: Theme.Stroke.hairline).fill()
            }
            if let side = content.sideColumn {
                side.draw(line: row.line, in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: row.rows.first?.height ?? rect.height))
            } else {
                let number = NSAttributedString(string: "\(row.line + 1)", attributes: attributes)
                number.draw(at: CGPoint(x: rect.maxX - Theme.TextViewer.textInset - number.size().width, y: rect.minY + textTop))
            }
        }
    }
}

/// Behind the transparent text: line washes, marked parts, find matches, markers for invisible characters and the note on a missing final newline.
final class TextViewerBackdrop: NSView {
    /// The interval of the text shown last, ended by the next draw.
    private var loading: Signposts.Interval?

    func endOnDraw(_ interval: Signposts.Interval) {
        loading?.end("replaced")
        loading = interval
        needsDisplay = true
    }

    weak var viewer: TextViewer?
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        defer {
            loading?.end()
            loading = nil
        }
        guard let viewer else { return }
        if viewer.drawsGround {
            Theme.surface0.setFill()
            bounds.fill()
        }
        guard let content = viewer.content else { return }
        if !viewer.drawsGround {
            // The gutter lets through what lies behind it, so a wash here would add to its own.
            let beside = NSBezierPath(rect: bounds)
            beside.appendRect(convert(viewer.gutter.frame, from: viewer))
            beside.windingRule = .evenOdd
            beside.addClip()
        }
        if let wash = viewer.backdropWash {
            wash.setFill()
            bounds.fill(using: .sourceOver)
        }
        // Left of a gutter moved aside by a glass panel the backdrop continues the gutter, so no strip of the text's wash shows between panel and gutter.
        let gutterStart = max(convert(viewer.gutter.frame.origin, from: viewer).x, 0)
        let beforeGutter = CGRect(x: 0, y: bounds.minY, width: gutterStart, height: bounds.height)
        if viewer.drawsGround {
            Theme.surface1.setFill()
            beforeGutter.fill()
        }
        let document = content.document
        let lines = viewer.visibleLines()
        let decorated = lines.compactMap { row -> (row: TextViewerLine, rect: CGRect, decoration: TextViewerDecoration)? in
            let rowRect = CGRect(x: 0, y: convert(NSPoint(x: 0, y: row.y), from: viewer).y, width: bounds.width, height: row.height)
            guard rowRect.intersects(dirtyRect), let decoration = content.decoration(row.line) else { return nil }
            return (row, rowRect, decoration)
        }
        for (_, rowRect, decoration) in decorated {
            guard let wash = decoration.wash else { continue }
            wash.setFill()
            rowRect.fill()
        }
        // Adjacent rows with the same hatch share one fill, so the stripes run on unbroken.
        var hatchRun: (rect: CGRect, colour: NSColor, phase: CGFloat, last: Int)?
        for (row, rowRect, decoration) in decorated {
            if let run = hatchRun, run.colour != decoration.hatch || run.last + 1 != row.line {
                Hatch.fill(NSBezierPath(rect: run.rect), colour: run.colour, phase: run.phase)
                hatchRun = nil
            }
            guard let hatch = decoration.hatch else { continue }
            if let run = hatchRun {
                hatchRun = (run.rect.union(rowRect), hatch, run.phase, row.line)
            } else {
                hatchRun = (rowRect, hatch, CGFloat(row.line) * row.height - rowRect.minY, row.line)
            }
        }
        if let run = hatchRun { Hatch.fill(NSBezierPath(rect: run.rect), colour: run.colour, phase: run.phase) }
        for (row, rowRect, decoration) in decorated {
            if gutterStart > 0 {
                for colour in [Theme.surface1, decoration.gutterWash].compactMap({ $0 }) {
                    colour.setFill()
                    rowRect.intersection(beforeGutter).fill()
                }
            }
            for mark in decoration.marks {
                mark.tint.setFill()
                rects(of: TextViewer.range(of: mark.columns, inLine: row.line, of: document), in: row.rows).forEach { $0.fill() }
            }
            if decoration.showsInvisibles { drawInvisibles(line: row.line, decoration: decoration, in: row.rows, document: document) }
        }
        drawRules(in: lines, content: content)
        drawCaretLine(in: lines, document: document)
        drawSelection(in: lines)
        drawMatches(in: lines)
        drawMissingNewlines(in: lines, content: content)
    }

    private func rects(of range: NSRange, in rows: [TextViewerRow]) -> [CGRect] {
        guard let viewer else { return [] }
        return viewer.rects(of: range, in: rows).map { convert($0, from: viewer) }
    }

    /// Where `offset` stands in `row`: its place sideways and the row's top.
    private func point(of offset: Int, in row: TextViewerRow) -> CGPoint? {
        guard let viewer, let x = viewer.x(of: offset, in: row) else { return nil }
        return convert(CGPoint(x: x, y: row.y), from: viewer)
    }

    private func drawRules(in lines: [TextViewerLine], content: TextViewer.Content) {
        guard let viewer else { return }
        for row in lines {
            guard let decoration = content.decoration(row.line) else { continue }
            let top = convert(NSPoint(x: 0, y: row.y), from: viewer).y
            for (colour, y) in [(decoration.ruleAbove, top), (decoration.ruleBelow, top + row.height)] {
                guard let colour else { continue }
                colour.setFill()
                CGRect(x: 0, y: y - Theme.Stroke.hairline / 2, width: bounds.width, height: Theme.Stroke.hairline).fill()
            }
        }
    }

    /// Over the line washes, so the caret's line shows on a band too; only while the caret selects nothing.
    private func drawCaretLine(in lines: [TextViewerLine], document: TextDocument) {
        guard let viewer, viewer.isEditable else { return }
        let selections = viewer.textView.selectionManager.textSelections.map(\.range)
        guard selections.count == 1, let caret = selections.first, caret.length == 0 else { return }
        let line = document.line(atOffset: caret.location)
        guard let row = lines.first(where: { $0.line == line }) else { return }
        Theme.ink.withAlphaComponent(Theme.TextViewer.caretLineTint).setFill()
        CGRect(x: 0, y: convert(NSPoint(x: 0, y: row.y), from: viewer).y, width: bounds.width, height: row.height).fill(using: .sourceOver)
    }

    /// A line selected through its end is filled to the right edge, as in native text views, as is every row the selection goes on from, and to the gutter where the selection covers its start; the line shows `⏎` for its line break, so a selected blank line is visible too; grey while the text has no focus.
    private func drawSelection(in lines: [TextViewerLine]) {
        guard let viewer else { return }
        if let other = viewer.linesSelectedWith {
            Self.selectionWash(of: other.viewer).setFill()
            for row in lines where other.lines.contains(row.line) {
                let textLeft = convert(viewer.scroll.frame, from: viewer).minX
                CGRect(x: textLeft, y: convert(NSPoint(x: 0, y: row.y), from: viewer).y, width: bounds.maxX - textLeft, height: row.height).fill(using: .sourceOver)
            }
        }
        let selections = viewer.textView.selectionManager.textSelections.map(\.range).filter { $0.length > 0 }
        guard !selections.isEmpty else { return }
        let wash = Self.selectionWash(of: viewer)
        let lineBreak = NSAttributedString(string: "⏎", attributes: [.font: Theme.mono, .foregroundColor: Theme.inkFaint])
        let carriageReturnWidth = NSAttributedString(string: "␍", attributes: [.font: Theme.mono]).size().width
        let textLeft = convert(viewer.scroll.frame, from: viewer).minX
        for row in lines {
            let decoration = viewer.content?.decoration(row.line)
            let lastRow = row.rows.count - 1
            for (index, row) in row.rows.enumerated() {
                let isLast = index == lastRow
                for selection in selections {
                    let start = max(selection.location, row.range.location)
                    let rowEnd = NSMaxRange(row.range)
                    // A selection from the end of a wrapped row on starts in the next one.
                    guard isLast ? start <= rowEnd : start < rowEnd, NSMaxRange(selection) > start || NSMaxRange(selection) > rowEnd else { continue }
                    guard let from = point(of: start, in: row) else { continue }
                    let throughEnd = NSMaxRange(selection) > rowEnd
                    let coversStart = start == row.range.location && (throughEnd || selection.location < start)
                    let to = throughEnd ? bounds.maxX : (point(of: NSMaxRange(selection), in: row)?.x ?? from.x)
                    let minX = coversStart ? textLeft : max(from.x, textLeft)
                    guard to > minX else { continue }
                    wash.setFill()
                    CGRect(x: minX, y: from.y, width: to - minX, height: row.height).fill()
                    guard isLast, throughEnd, let end = point(of: rowEnd, in: row) else { continue }
                    // After the `␍` that invisibles draw for a CR LF line.
                    let shift = decoration.map { $0.showsInvisibles && $0.carriageReturn } == true ? carriageReturnWidth : 0
                    lineBreak.draw(at: CGPoint(x: max(end.x, textLeft) + shift, y: from.y + (row.height - lineBreak.size().height) / 2))
                }
            }
        }
    }

    private static func selectionWash(of viewer: TextViewer) -> NSColor {
        let focused = viewer.window?.firstResponder === viewer.textView && viewer.window?.isKeyWindow == true
        return (focused ? Theme.sky : Theme.inkFaint).withAlphaComponent(Theme.TextViewer.selectionWash)
    }

    private func drawMatches(in lines: [TextViewerLine]) {
        guard let viewer, let find = viewer.find, let document = viewer.content?.document, let first = lines.first?.line, let last = lines.last?.line else { return }
        let visible = NSRange(location: document.lineStarts[first], length: NSMaxRange(document.range(ofLine: last)) - document.lineStarts[first])
        let rows = lines.flatMap(\.rows)
        for (index, match) in find.matches.enumerated() where NSIntersectionRange(match, visible).length > 0 {
            Theme.ochre.withAlphaComponent(index == viewer.currentMatch ? Theme.TextViewer.currentMatchWash : Theme.TextViewer.matchWash).setFill()
            for rect in rects(of: match, in: rows) {
                NSBezierPath(roundedRect: rect, xRadius: Theme.Radius.xs, yRadius: Theme.Radius.xs).fill()
            }
        }
    }

    /// `→` for a tab, `·` for a trailing space, a dot under characters that take no room or look like a space, `␍` after a CR LF line.
    private func drawInvisibles(line: Int, decoration: TextViewerDecoration, in rows: [TextViewerRow], document: TextDocument) {
        let lineRange = document.range(ofLine: line)
        let text = (document.text as NSString).substring(with: lineRange) as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.mono, .foregroundColor: Theme.inkFaint]
        var trailingStart = text.length
        while trailingStart > 0, text.character(at: trailingStart - 1) == 0x20 { trailingStart -= 1 }
        for column in 0..<text.length {
            let character = text.character(at: column)
            let marker: String? = switch character {
            case 0x09: "→"
            case 0x20 where column >= trailingStart: "·"
            case 0x00A0, 0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF, 0x00AD: "•"
            default: nil
            }
            guard let marker, let rect = rects(of: NSRange(location: lineRange.location + column, length: 1), in: rows).first else { continue }
            let glyph = NSAttributedString(string: marker, attributes: attributes)
            glyph.draw(at: CGPoint(x: rect.minX, y: rect.midY - glyph.size().height / 2))
        }
        if decoration.carriageReturn, let last = rows.last, let end = point(of: NSMaxRange(lineRange), in: last) {
            let glyph = NSAttributedString(string: "␍", attributes: attributes)
            glyph.draw(at: CGPoint(x: end.x, y: end.y + (last.height - glyph.size().height) / 2))
        }
    }

    private func drawMissingNewlines(in lines: [TextViewerLine], content: TextViewer.Content) {
        let note = NSAttributedString(string: "  " + String(localized: "diff.noNewlineAtEnd", defaultValue: "⏎ missing at end of file", bundle: .module, comment: "Marks a last line without a newline"), attributes: [.font: Theme.caption, .foregroundColor: Theme.inkFaint])
        for row in lines {
            let isLast = row.line == content.document.lineCount - 1
            let missing = content.decoration(row.line)?.missingNewline ?? (isLast && content.document.missingFinalNewline)
            guard missing, let last = row.rows.last, let end = point(of: NSMaxRange(last.range), in: last) else { continue }
            note.draw(at: CGPoint(x: end.x, y: end.y + (last.height - note.size().height) / 2))
        }
    }
}

/// CodeEditTextView sizes its text to the scroll view's `contentSize`, taking off the content insets only from the height; without them off the width too, the overview ruler's inset would always leave the text a strip to scroll sideways.
final class InsetScrollView: NSScrollView {
    override var contentSize: NSSize {
        let size = super.contentSize
        return NSSize(width: max(size.width - contentInsets.left - contentInsets.right, 0), height: size.height)
    }
}

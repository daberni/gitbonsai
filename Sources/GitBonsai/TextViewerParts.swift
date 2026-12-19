import GitBonsaiCore
import AppKit
import CodeEditTextView
import TextViewerModel

/// The text itself: CodeEditTextView, read-only, with the viewer's keys for find and go to line while it has the focus.
final class ViewerTextView: TextView {
    weak var viewer: TextViewer?

    /// The text takes the focus on a click, so ⌘F, ⌘G and ⌘L reach the viewer.
    override var acceptsFirstResponder: Bool { true }

    /// A hunk's text never scrolls itself: a selection dragged past its edges scrolls the diff around it, which keeps all hunks in step.
    override func autoscroll(with event: NSEvent) -> Bool {
        guard let viewer, viewer.placement == .hunk, let stack = viewer.superview?.superview else { return super.autoscroll(with: event) }
        return stack.autoscroll(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        viewer?.backdrop.needsDisplay = true
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        viewer?.backdrop.needsDisplay = true
        return super.resignFirstResponder()
    }

    /// Plain text without colours, so a paste into an editor takes the code alone.
    override func copy(_ sender: AnyObject) {
        guard let viewer, !viewer.isEditable else { return super.copy(sender) }
        guard !viewer.selectedText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(viewer.selectedText, forType: .string)
    }

    /// Read-only text offers Copy and what the caller adds, in place of the library's menu, whose Cut and Paste would do nothing; its `menu(for:)` cannot be overridden.
    override func rightMouseDown(with event: NSEvent) {
        guard let viewer, !viewer.isEditable else { return super.rightMouseDown(with: event) }
        let offset = layoutManager.textOffsetAtPoint(convert(event.locationInWindow, from: nil))
        let line = offset.flatMap { viewer.content?.document.line(atOffset: $0) }
        NSMenu.popUpContextMenu(contextMenu(of: viewer, clickedLine: line), with: event, for: self)
    }

    private func contextMenu(of viewer: TextViewer, clickedLine: Int?) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: String(localized: "menu.edit.copy", defaultValue: "Copy", bundle: .module), action: #selector(copy(_:)), keyEquivalent: "c").target = self
        let extra = viewer.contextMenuItems?(clickedLine) ?? []
        if !extra.isEmpty {
            menu.addItem(.separator())
            extra.forEach(menu.addItem)
        }
        return menu
    }

    override func cancelOperation(_ sender: Any?) {
        guard let viewer, !viewer.findBar.isHidden else { return super.cancelOperation(sender) }
        viewer.hideFindBar()
    }

    // MARK: Accessibility

    override func accessibilityLabel() -> String? {
        String(localized: "files.viewer.accessibility.label", defaultValue: "File text", bundle: .module, comment: "Accessibility label of the read-only text viewer")
    }

    /// The line with the caret, which VoiceOver reads with the text.
    override func accessibilityValueDescription() -> String? {
        guard let viewer, let selection = viewer.selections.first else { return nil }
        return String(localized: "files.viewer.accessibility.line", defaultValue: "Line \(selection.start.line + 1)", bundle: .module, comment: "Accessibility description of the line with the caret")
    }
}

/// Line numbers or the caller's side column, outside the scroll view so they stay in place sideways and are never selected or copied.
final class TextViewerGutter: NSView {
    weak var viewer: TextViewer?
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.surface1.setFill()
        bounds.fill()
        guard let viewer, let content = viewer.content else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.mono, .foregroundColor: Theme.inkFaint]
        let textTop = (Theme.TextViewer.lineHeight - ceil(Theme.mono.ascender - Theme.mono.descender + Theme.mono.leading)) / 2
        for row in viewer.visibleLines() {
            let rect = CGRect(x: 0, y: convert(NSPoint(x: 0, y: row.y), from: viewer).y, width: bounds.width, height: row.height)
            guard rect.intersects(dirtyRect) else { continue }
            if let wash = content.decorations[row.line]?.gutterWash {
                wash.setFill()
                rect.fill()
            }
            let decoration = content.decorations[row.line]
            for (colour, y) in [(decoration?.ruleAbove, rect.minY), (decoration?.ruleBelow, rect.maxY)] {
                guard let colour else { continue }
                colour.setFill()
                CGRect(x: rect.minX, y: y - Theme.Stroke.hairline / 2, width: rect.width, height: Theme.Stroke.hairline).fill()
            }
            if let side = content.sideColumn {
                side.draw(line: row.line, in: rect)
            } else {
                let number = NSAttributedString(string: "\(row.line + 1)", attributes: attributes)
                number.draw(at: CGPoint(x: rect.maxX - Theme.TextViewer.textInset - number.size().width, y: rect.minY + textTop))
            }
        }
    }
}

/// Behind the transparent text: line washes, marked parts, find matches, markers for invisible characters and the note on a missing final newline.
final class TextViewerBackdrop: NSView {
    weak var viewer: TextViewer?
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.surface0.setFill()
        bounds.fill()
        guard let viewer, let content = viewer.content else { return }
        if let wash = viewer.backdropWash {
            wash.setFill()
            bounds.fill(using: .sourceOver)
        }
        // Left of a gutter moved aside by a glass panel the backdrop continues the gutter, so no strip of the text's wash shows between panel and gutter.
        let gutterStart = max(convert(viewer.gutter.frame.origin, from: viewer).x, 0)
        let beforeGutter = CGRect(x: 0, y: bounds.minY, width: gutterStart, height: bounds.height)
        Theme.surface1.setFill()
        beforeGutter.fill()
        let document = content.document
        let lines = viewer.visibleLines()
        let decorated = lines.compactMap { row -> (row: (line: Int, y: CGFloat, height: CGFloat), rect: CGRect, decoration: TextViewerDecoration)? in
            let rowRect = CGRect(x: 0, y: convert(NSPoint(x: 0, y: row.y), from: viewer).y, width: bounds.width, height: row.height)
            guard rowRect.intersects(dirtyRect), let decoration = content.decorations[row.line] else { return nil }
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
                guard let rect = rect(of: TextViewer.range(of: mark.columns, inLine: row.line, of: document)) else { continue }
                mark.tint.setFill()
                CGRect(x: rect.minX, y: rowRect.minY, width: rect.width, height: rowRect.height).fill()
            }
            if decoration.showsInvisibles { drawInvisibles(line: row.line, decoration: decoration, in: rowRect, document: document) }
        }
        drawRules(in: lines, content: content)
        drawCaretLine(in: lines, document: document)
        drawSelection(in: lines, document: document)
        drawMatches(in: lines)
        drawMissingNewlines(in: lines, content: content)
    }

    private func rect(of range: NSRange) -> CGRect? {
        guard let viewer, let rect = viewer.rect(of: range) else { return nil }
        return convert(rect, from: viewer)
    }

    private func drawRules(in lines: [(line: Int, y: CGFloat, height: CGFloat)], content: TextViewer.Content) {
        guard let viewer else { return }
        for row in lines {
            guard let decoration = content.decorations[row.line] else { continue }
            let top = convert(NSPoint(x: 0, y: row.y), from: viewer).y
            for (colour, y) in [(decoration.ruleAbove, top), (decoration.ruleBelow, top + row.height)] {
                guard let colour else { continue }
                colour.setFill()
                CGRect(x: 0, y: y - Theme.Stroke.hairline / 2, width: bounds.width, height: Theme.Stroke.hairline).fill()
            }
        }
    }

    /// Over the line washes, so the caret's line shows on a band too; only while the caret selects nothing.
    private func drawCaretLine(in lines: [(line: Int, y: CGFloat, height: CGFloat)], document: TextDocument) {
        guard let viewer, let wash = viewer.caretLineWash else { return }
        let selections = viewer.textView.selectionManager.textSelections.map(\.range)
        guard selections.count == 1, let caret = selections.first, caret.length == 0 else { return }
        let line = document.line(atOffset: caret.location)
        guard let row = lines.first(where: { $0.line == line }) else { return }
        wash.setFill()
        CGRect(x: 0, y: convert(NSPoint(x: 0, y: row.y), from: viewer).y, width: bounds.width, height: row.height).fill(using: .sourceOver)
    }

    /// A line selected through its end is filled to the right edge, as in native text views, and shows `⏎` for its line break, so a selected blank line is visible too; grey while the text has no focus.
    private func drawSelection(in lines: [(line: Int, y: CGFloat, height: CGFloat)], document: TextDocument) {
        guard let viewer else { return }
        let selections = viewer.textView.selectionManager.textSelections.map(\.range).filter { $0.length > 0 }
        guard !selections.isEmpty else { return }
        let focused = viewer.window?.firstResponder === viewer.textView && viewer.window?.isKeyWindow == true
        let wash = (focused ? Theme.sky : Theme.inkFaint).withAlphaComponent(Theme.TextViewer.selectionWash)
        let lineBreak = NSAttributedString(string: "⏎", attributes: [.font: Theme.mono, .foregroundColor: Theme.inkFaint])
        let carriageReturnWidth = NSAttributedString(string: "␍", attributes: [.font: Theme.mono]).size().width
        let textLeft = convert(viewer.scroll.frame, from: viewer).minX
        for row in lines {
            let lineRange = document.range(ofLine: row.line)
            let y = convert(NSPoint(x: 0, y: row.y), from: viewer).y
            for selection in selections {
                let start = max(selection.location, lineRange.location)
                guard start <= NSMaxRange(lineRange), NSMaxRange(selection) > start || NSMaxRange(selection) > NSMaxRange(lineRange) else { continue }
                guard let from = rect(of: NSRange(location: start, length: 0)) else { continue }
                let throughEnd = NSMaxRange(selection) > NSMaxRange(lineRange)
                let to = throughEnd ? bounds.maxX : (rect(of: NSRange(location: NSMaxRange(selection), length: 0))?.minX ?? from.minX)
                let minX = max(from.minX, textLeft)
                guard to > minX else { continue }
                wash.setFill()
                CGRect(x: minX, y: y, width: to - minX, height: row.height).fill()
                guard throughEnd, let end = rect(of: NSRange(location: NSMaxRange(lineRange), length: 0)) else { continue }
                // After the `␍` that invisibles draw for a CR LF line.
                let decoration = viewer.content?.decorations[row.line]
                let shift = decoration.map { $0.showsInvisibles && $0.carriageReturn } == true ? carriageReturnWidth : 0
                lineBreak.draw(at: CGPoint(x: max(end.minX, textLeft) + shift, y: y + (row.height - lineBreak.size().height) / 2))
            }
        }
    }

    private func drawMatches(in lines: [(line: Int, y: CGFloat, height: CGFloat)]) {
        guard let viewer, let find = viewer.find, let document = viewer.content?.document, let first = lines.first?.line, let last = lines.last?.line else { return }
        let visible = NSRange(location: document.lineStarts[first], length: NSMaxRange(document.range(ofLine: last)) - document.lineStarts[first])
        for (index, match) in find.matches.enumerated() where NSIntersectionRange(match, visible).length > 0 {
            guard let rect = rect(of: match) else { continue }
            Theme.ochre.withAlphaComponent(index == viewer.currentMatch ? Theme.TextViewer.currentMatchWash : Theme.TextViewer.matchWash).setFill()
            NSBezierPath(roundedRect: rect, xRadius: Theme.Radius.xs, yRadius: Theme.Radius.xs).fill()
        }
    }

    /// `→` for a tab, `·` for a trailing space, a dot under characters that take no room or look like a space, `␍` after a CR LF line.
    private func drawInvisibles(line: Int, decoration: TextViewerDecoration, in rowRect: CGRect, document: TextDocument) {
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
            guard let marker, let rect = rect(of: NSRange(location: lineRange.location + column, length: 1)) else { continue }
            let glyph = NSAttributedString(string: marker, attributes: attributes)
            glyph.draw(at: CGPoint(x: rect.minX, y: rowRect.midY - glyph.size().height / 2))
        }
        if decoration.carriageReturn, let end = rect(of: NSRange(location: NSMaxRange(lineRange), length: 0)) {
            let glyph = NSAttributedString(string: "␍", attributes: attributes)
            glyph.draw(at: CGPoint(x: end.minX, y: rowRect.midY - glyph.size().height / 2))
        }
    }

    private func drawMissingNewlines(in lines: [(line: Int, y: CGFloat, height: CGFloat)], content: TextViewer.Content) {
        let note = NSAttributedString(string: "  " + String(localized: "diff.noNewlineAtEnd", defaultValue: "⏎ missing at end of file", bundle: .module, comment: "Marks a last line without a newline"), attributes: [.font: Theme.caption, .foregroundColor: Theme.inkFaint])
        for row in lines {
            let isLast = row.line == content.document.lineCount - 1
            let missing = content.decorations[row.line]?.missingNewline ?? (isLast && content.document.missingFinalNewline)
            guard missing, let end = rect(of: NSRange(location: NSMaxRange(content.document.range(ofLine: row.line)), length: 0)) else { continue }
            let y = convert(NSPoint(x: 0, y: row.y), from: viewer).y
            note.draw(at: CGPoint(x: end.minX, y: y + (row.height - note.size().height) / 2))
        }
    }
}

/// A hunk's text is exactly as tall as the hunk, so it stays at its top; only the sideways offset moves.
final class HunkClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposedBounds)
        bounds.origin.y = 0
        return bounds
    }

    override func scroll(to newOrigin: NSPoint) {
        super.scroll(to: NSPoint(x: newOrigin.x, y: 0))
    }
}

/// The text of one hunk scrolls neither way itself: every scroll goes to the diff around it, which moves all hunks sideways together.
final class PassingScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }
}

/// CodeEditTextView sizes its text to the scroll view's `contentSize`, taking off the content insets only from the height; without them off the width too, the overview ruler's inset would always leave the text a strip to scroll sideways.
final class InsetScrollView: NSScrollView {
    override var contentSize: NSSize {
        let size = super.contentSize
        return NSSize(width: max(size.width - contentInsets.left - contentInsets.right, 0), height: size.height)
    }
}

import AppKit
import CodeEditTextView
import TextViewerModel

/// The selection, the caret and where the view is scrolled to.
extension TextViewer {
    /// The selected text, lines joined with a newline; the gutter and the side column are never part of it.
    var selectedText: String {
        guard let document = content?.document else { return "" }
        let text = document.text as NSString
        return textView.selectionManager.textSelections.filter { $0.range.length > 0 }.map { text.substring(with: $0.range) }.joined(separator: "\n")
    }

    /// Lines a selection with at least one character touches; a bare caret selects nothing.
    var linesWithSelectedText: IndexSet {
        guard let document = content?.document else { return [] }
        return IndexSet(textView.selectionManager.textSelections.filter { $0.range.length > 0 }.flatMap { Array(document.selection(of: $0.range).lines) })
    }

    /// CodeEditTextView neither ends the selection nor places a caret on a single click into read-only text, and its double and triple clicks only grow a caret into the word or line around it; a native text view does both.
    @objc func clicked(_ recognizer: NSClickGestureRecognizer) {
        guard !isEditable, let event = NSApp.currentEvent, event.clickCount == 1, !event.modifierFlags.contains(.shift) else { return }
        placeCaret(at: recognizer.location(in: textView))
    }

    /// The caret stays invisible while the text is read-only (see `isEditable`); it only anchors the next double or triple click.
    func placeCaret(at point: NSPoint) {
        guard let offset = textView.layoutManager.textOffsetAtPoint(point) else { return clearSelection() }
        textView.selectionManager.setSelectedRanges([NSRange(location: offset, length: 0)])
        textView.needsDisplay = true
    }

    func clearSelection() {
        guard !textView.selectionManager.textSelections.isEmpty else { return }
        textView.selectionManager.setSelectedRanges([])
        textView.needsDisplay = true
    }

    var selections: [TextSelection] {
        guard let document = content?.document else { return [] }
        return textView.selectionManager.textSelections.map { document.selection(of: $0.range) }
    }

    /// Every line any selection touches.
    var selectedLines: IndexSet {
        IndexSet(selections.flatMap { Array($0.lines) })
    }

    @objc func selectionChanged() {
        backdrop.needsDisplay = true
        onSelectionChange?(selections)
    }

    /// Brings a line to the middle of the view and puts the caret at its start.
    func goToLine(_ line: Int) {
        guard let document = content?.document else { return }
        let range = document.range(ofLine: min(max(line, 0), document.lineCount - 1))
        textView.scrollToRange(range, center: true)
        window?.makeFirstResponder(textView)
    }

    /// Brings a line to the top of the view, for callers that jump between places such as the changes of a diff.
    func scrollToTop(line: Int, resettingSideways: Bool) {
        // A text set just now has no height until it is laid out.
        layoutSubtreeIfNeeded()
        let y = CGFloat(max(line, 0)) * Theme.TextViewer.lineHeight
        let maxY = max(0, textView.frame.height - scroll.contentView.bounds.height)
        let x = resettingSideways ? 0 : scroll.contentView.bounds.minX
        scroll.contentView.scroll(to: NSPoint(x: x, y: min(y, maxY)))
        scroll.reflectScrolledClipView(scroll.contentView)
        refresh()
    }

    /// The first line at the top of the view.
    var topLine: Int { Int(scroll.contentView.bounds.minY / Theme.TextViewer.lineHeight) }
    var topOffset: CGFloat { scroll.contentView.bounds.minY }
    var lastTopOffset: CGFloat { max(0, textView.frame.height - scroll.contentView.bounds.height) }
}

import GitBonsaiCore
import AppKit
import CodeEditTextView
import TextViewerModel

/// The selection, the caret and where the view is scrolled to.
extension TextViewer {
    /// The selected text, lines joined with a newline; the gutter and the side column are never part of it.
    var selectedText: String {
        guard let document = content?.document else { return "" }
        let text = document.text as NSString
        let ranges = textView.selectionManager.textSelections.map(\.range).filter { $0.length > 0 }
        let parts = ranges.map { range in
            // Spacers between the lines only keep room for a view.
            document.selection(of: range).lines.split(whereSeparator: linePositions.isSpacer).map { lines in
                let start = document.range(ofLine: lines.first!).location
                let run = NSRange(location: start, length: NSMaxRange(document.range(ofLine: lines.last!)) + 1 - start)
                return text.substring(with: NSIntersectionRange(range, run))
            }.joined()
        }
        return parts.joined(separator: "\n")
    }

    /// Lines a selection with at least one character touches; a bare caret selects nothing.
    var linesWithSelectedText: IndexSet {
        guard let document = content?.document else { return [] }
        return IndexSet(textView.selectionManager.textSelections.filter { $0.range.length > 0 }.flatMap { Array(document.selection(of: $0.range).lines) })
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

    @objc func selectionChanged() {
        keepSelectionInScope()
        backdrop.needsDisplay = true
        onSelectionChange?(selections)
    }

    /// Cuts the selection off at the end of the scope it was started in. The ranges change in place, so the text view goes on extending the same selection.
    private func keepSelectionInScope() {
        let selections = textView.selectionManager.textSelections
        guard let selectionScope, let first = selections.first?.range, let last = selections.last?.range else { return }
        if selections.count == 1, first.length == 0 {
            selectionStart = first.location
            return
        }
        let start = selectionStart.flatMap { (first.location...last.max).contains($0) ? $0 : nil } ?? first.location
        let scope = selectionScope(start)
        for selection in selections {
            let lower = min(max(selection.range.location, scope.location), scope.max)
            let upper = min(max(selection.range.max, scope.location), scope.max)
            selection.range = NSRange(location: lower, length: upper - lower)
        }
    }

    /// Goes to the line with a number of the gutter.
    func goToLine(numbered number: Int) {
        if let onGoToLine { onGoToLine(number) } else { goToLine(number - 1) }
    }

    /// Brings a line to the middle of the view and puts the caret at its start.
    func goToLine(_ line: Int) {
        guard let document = content?.document else { return }
        let range = document.range(ofLine: min(max(line, 0), document.lineCount - 1))
        textView.selectionManager.setSelectedRanges([NSRange(location: range.location, length: 0)])
        reveal(range)
        window?.makeFirstResponder(textView)
    }

    /// Brings a range to the middle of the view.
    func reveal(_ range: NSRange) {
        textView.scrollToRange(range, center: true)
        if let document = content?.document { onReveal?(document.line(atOffset: range.location)) }
    }

    /// Brings a line to the top of the view, for callers that jump between places such as the changes of a diff.
    func scrollToTop(line: Int, resettingSideways: Bool) {
        // A text set just now has no height until it is laid out.
        layoutSubtreeIfNeeded()
        scrollText(to: linePositions.y(ofLine: line), sideways: resettingSideways ? 0 : nil)
        refresh()
    }

    /// Scrolls as far down as the text reaches; nil keeps the place sideways.
    func scrollText(to y: CGFloat, sideways x: CGFloat? = nil) {
        scroll.contentView.scroll(to: NSPoint(x: x ?? scroll.contentView.bounds.minX, y: min(max(y, 0), lastTopOffset)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// The first line at the top of the view.
    var topLine: Int { linePositions.line(at: topOffset) }
    var topOffset: CGFloat { scroll.contentView.bounds.minY }
    var lastTopOffset: CGFloat { max(0, textView.frame.height - scroll.contentView.bounds.height) }
}

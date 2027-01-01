import GitBonsaiCore
import AppKit
import GitEngine
import TextViewerModel

/// A text viewer with a column of a diff: the text across the whole width, or one of two sides.
@MainActor
final class DiffPane {
    let viewer = TextViewer()
    private(set) var column: DiffColumn?

    init() {
        viewer.selectionScope = { [weak self] in self?.selectableRange(from: $0) ?? NSRange(location: $0, length: 0) }
        viewer.numberOfLine = { [weak self] in self?.column?.line($0).flatMap { $0.newNumber ?? $0.oldNumber } }
    }

    /// Shows another text. `isPlain` tells lines that only keep room and have no look.
    func show(_ column: DiffColumn, spacers: [(line: Int, height: CGFloat)], isPlain: @escaping (Int) -> Bool = { _ in false }) {
        self.column = column
        let sideColumn: TextViewerSideColumn = if let file = column.files.first, file.showsBlame, let block = column.blocks.first {
            BlameSideColumn(file: file, firstLine: block.lines.lowerBound)
        } else {
            DiffSideColumn(side: column.side) { [weak self] in self?.column?.line($0) }
        }
        let decoration: (Int) -> TextViewerDecoration? = { [weak self] in isPlain($0) ? nil : self?.column?.decoration(ofLine: $0) }
        let colours = { [weak self] range in self?.column?.colours(in: range) ?? [] }
        viewer.show(TextViewer.Content(document: column.document, decoration: decoration, colours: colours, sideColumn: sideColumn, spacers: spacers))
    }

    /// The same text was read again.
    func take(_ column: DiffColumn) {
        self.column = column
        viewer.redrawText()
        viewer.gutter.contentReplaced()
        viewer.refresh()
    }

    /// Whether the column's lines are laid out; while the text is being replaced they are not yet.
    var isLaidOut: Bool { viewer.linePositions.lineCount == column?.document.lineCount }

    // MARK: Selection

    /// The selected lines by hunk, as places among each hunk's shown lines.
    var selectedLines: [Int: IndexSet] { column?.byHunk(viewer.linesWithSelectedText) ?? [:] }

    private func selectableRange(from offset: Int) -> NSRange? {
        guard let column, let lines = column.selectableLines(from: column.document.line(atOffset: offset)), !lines.isEmpty else { return nil }
        let start = column.document.range(ofLine: lines.lowerBound).location
        return NSRange(location: start, length: NSMaxRange(column.document.range(ofLine: lines.upperBound - 1)) - start)
    }
}

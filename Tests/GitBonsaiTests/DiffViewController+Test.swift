import AppKit
@testable import GitBonsai
@testable import GitBonsaiCore

/// What the tests ask of the diff on screen.
extension DiffViewController {
    /// The file shown alone, once it is read.
    var file: DiffFile? { files.count == 1 ? files.first : nil }
    var selection: FileSelection? { file?.selection }
    var viewer: TextViewer { text.viewer }
    /// The header of the file at the top.
    var header: DiffHeaderView { text.fileHeader }
    var hunkCount: Int { text.text.hunks.count }

    /// The lines of a hunk within the text, without its header and the rows over hidden lines.
    func lines(ofHunk hunk: Int) -> Range<Int> {
        text.text.hunks[hunk].block.map { text.text.blocks[$0].lines } ?? 0..<0
    }

    func string(ofHunk hunk: Int) -> String {
        text.text.document.text.components(separatedBy: "\n")[lines(ofHunk: hunk)].joined(separator: "\n")
    }

    /// How far down the text a line starts.
    func y(ofLine line: Int) -> CGFloat { viewer.linePositions.y(ofLine: line) }
}

extension TextViewer {
    /// How far the text is scrolled to the right.
    var sidewaysOffset: CGFloat {
        get { scroll.contentView.bounds.minX }
        set { scrollText(to: topOffset, sideways: newValue) }
    }
}

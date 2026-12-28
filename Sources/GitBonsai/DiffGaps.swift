import Foundation
import GitEngine

/// The unchanged lines a diff leaves out before, between and after its hunks, and how many of them are shown: below the hunk above a gap, above the hunk below it.
/// The hunks alone give the size of every gap but the last, which follows once the new version's length is known; the lines themselves come from the whole file, read only once the first gap is expanded.
/// It knows nothing of how hunks are laid out, so a unified and a side-by-side diff can show the same expansion.
struct DiffGaps: Equatable {
    /// Lines one click shows, or the rest of the gap when fewer are left.
    static let step = 20

    enum Direction {
        case down
        case up
    }

    struct Gap: Equatable {
        /// Nil while unknown: the gap after the last hunk, until the file's length is known.
        var count: Int?
        /// The gap's lines as indices into the whole file's lines, once it is read.
        var lines: Range<Int>?
        /// Lines shown below the hunk above and above the hunk below.
        var down = 0
        var up = 0

        var hidden: Int? { count.map { $0 - down - up } }
    }

    /// One more gap than hunks: before the first, between each pair and after the last; empty without hunks and once closed.
    private(set) var gaps: [Gap] = []
    private var fileLines: [DiffLine] = []
    private let hunkHeaders: [String]
    private let hunkLines: [[DiffLine]]
    /// The last hunk's last line in the new version; nil where nothing can follow it.
    private var lastHunkEnd: Int?

    init(hunks: [DiffHunk]) {
        hunkHeaders = hunks.map(\.header)
        hunkLines = hunks.map(\.lines)
        guard !hunks.isEmpty else { return }
        // Old lines up to a hunk: a hunk without old lines starts after its start line, any other one at it.
        func before(_ hunk: DiffHunk) -> Int { hunk.oldCount == 0 ? hunk.oldStart : hunk.oldStart - 1 }
        let ends = hunks.map { before($0) + $0.oldCount }
        let counts = hunks.indices.map { before(hunks[$0]) - ($0 == 0 ? 0 : ends[$0 - 1]) }
        // Nothing follows a last hunk that ends with less context than git gives, nor one without a side, as in an added or deleted file.
        let last = hunks[hunks.count - 1]
        let endsFile = last.oldStart == 0 || last.newStart == 0 || last.lines.reversed().prefix { $0.kind == .context }.count < FileDiff.contextLineCount
        if !endsFile { lastHunkEnd = last.newStart + last.newCount - 1 }
        gaps = (counts.map { Optional($0) } + [endsFile ? 0 : nil]).map { Gap(count: $0) }
    }

    /// Whether expanding needs the whole file first.
    var needsFileLines: Bool { !gaps.isEmpty && fileLines.isEmpty }

    /// Places the gaps in the whole file's lines; false when they do not match the hunks, and expanding stays impossible.
    @discardableResult
    mutating func attach(fileLines lines: [DiffLine]) -> Bool {
        guard !gaps.isEmpty, !lines.isEmpty else { return false }
        // A line's pair of old and new number occurs once in the file, and a hunk's lines follow each other there.
        let lineOfNumbers = Dictionary(lines.enumerated().map { (NumberPair($1), $0) }, uniquingKeysWith: { first, _ in first })
        var bounds: [Range<Int>] = []
        for hunk in hunkLines {
            guard let first = hunk.first, let start = lineOfNumbers[NumberPair(first)], start >= (bounds.last?.upperBound ?? 0), start + hunk.count <= lines.count else { return false }
            bounds.append(start..<(start + hunk.count))
        }
        let ranges = zip([0] + bounds.map(\.upperBound), bounds.map(\.lowerBound) + [lines.count]).map { $0..<$1 }
        // The last gap's size came from a read of its own, so only the hunks' own gaps have to fit.
        guard zip(gaps, ranges).dropLast().allSatisfy({ $0.count == $1.count }) else { return false }
        for index in gaps.indices {
            gaps[index].lines = ranges[index]
            gaps[index].count = ranges[index].count
        }
        fileLines = lines
        return true
    }

    /// Sizes the gap after the last hunk from the length of the file's new version; once the whole file is attached, its lines have done that.
    mutating func take(lineCount: Int) {
        guard needsFileLines, let last = lastHunkEnd, last <= lineCount else { return }
        gaps[gaps.count - 1].count = lineCount - last
    }

    /// Leaves no gap to expand, for a file whose lines cannot be read; the hunks stay known.
    mutating func close() { gaps = [] }

    /// The same hunks keep the lines `previous` showed around them and the file it read.
    func keepingExpansion(of previous: DiffGaps) -> DiffGaps {
        hunkHeaders == previous.hunkHeaders && hunkLines == previous.hunkLines ? previous : self
    }

    /// The lines still hidden in each gap; nil where the size is not known yet.
    var hidden: [Int?] { gaps.map(\.hidden) }

    /// Shows a step more of `gap`: down below the hunk above it, up above the hunk below it. Needs the whole file attached.
    mutating func expand(_ gap: Int, _ direction: Direction) {
        guard gaps.indices.contains(gap), gaps[gap].lines != nil, let hidden = gaps[gap].hidden else { return }
        let count = min(Self.step, hidden)
        switch direction {
        case .down: gaps[gap].down += count
        case .up: gaps[gap].up += count
        }
    }

    /// Every line shown from the gaps.
    var shownLines: [DiffLine] {
        gaps.flatMap { gap in gap.lines.map { fileLines[$0.lowerBound..<($0.lowerBound + gap.down)] + fileLines[($0.upperBound - gap.up)..<$0.upperBound] } ?? [] }
    }

    /// How many lines of the file are shown above the hunk's own lines.
    func leadingCount(ofHunk hunk: Int) -> Int {
        gaps.indices.contains(hunk) ? gaps[hunk].up : 0
    }

    /// The hunk's lines with the shown lines of the gaps around it.
    func lines(ofHunk hunk: Int, _ hunkLines: [DiffLine]) -> [DiffLine] {
        guard gaps.indices.contains(hunk + 1), let above = gaps[hunk].lines, let below = gaps[hunk + 1].lines else { return hunkLines }
        return Array(fileLines[(above.upperBound - gaps[hunk].up)..<above.upperBound]) + hunkLines + Array(fileLines[below.lowerBound..<(below.lowerBound + gaps[hunk + 1].down)])
    }

    /// The lines of the hunk itself among lines shown with it, as indices into the hunk; lines of the gaps are no part of the hunk and drop out.
    func hunkLines(_ shown: IndexSet, ofHunk hunk: Int) -> IndexSet {
        guard hunkLines.indices.contains(hunk) else { return [] }
        let leading = leadingCount(ofHunk: hunk)
        return IndexSet(shown.map { $0 - leading }.filter { (0..<hunkLines[hunk].count).contains($0) })
    }
}

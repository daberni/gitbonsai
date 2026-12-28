import GitBonsaiCore
import AppKit
import GitEngine
import TextViewerModel

/// The hunks whose old and new version stand side by side, as the texts of two viewers. Each hunk has a spacer line above it that keeps room for what the main text shows there, and a last one ends the text.
@MainActor
struct DiffSides {
    /// The two versions of a hunk; its index is that of its block in both columns.
    struct Pair {
        /// The line of the main text that keeps room for it.
        let room: Int
        /// By the hunk's shown lines.
        fileprivate let ranges: [ChangedRange]
        /// The same ranges as lines of the old and the new column.
        fileprivate let changes: [(old: Range<Int>, new: Range<Int>)]
    }

    /// A change by the heights of its lines on both sides and how far down the hunk it starts on each.
    struct Change {
        let oldStart: CGFloat
        let newStart: CGFloat
        let old: CGFloat
        let new: CGFloat
    }

    let old: DiffColumn
    let new: DiffColumn
    let pairs: [Pair]

    func column(_ side: DiffColumn.Side) -> DiffColumn { side == .old ? old : new }

    func pairs(ofFile file: Int) -> Range<Int> { new.blocks(ofFile: file).indices }

    // MARK: Heights

    /// How tall both versions of a hunk are, by the places of the columns' lines.
    func heights(ofPair pair: Int, old: LinePositions, new: LinePositions) -> (old: CGFloat, new: CGFloat) {
        (old.height(ofLines: self.old.blocks[pair].lines), new.height(ofLines: self.new.blocks[pair].lines))
    }

    func changes(ofPair pair: Int, old: LinePositions, new: LinePositions) -> [Change] {
        let oldTop = old.y(ofLine: self.old.blocks[pair].lines.lowerBound)
        let newTop = new.y(ofLine: self.new.blocks[pair].lines.lowerBound)
        return pairs[pair].changes.map { change in
            Change(oldStart: old.y(ofLine: change.old.lowerBound) - oldTop, newStart: new.y(ofLine: change.new.lowerBound) - newTop, old: old.height(ofLines: change.old), new: new.height(ofLines: change.new))
        }
    }

    /// The lines of a change on both sides, for the band between them.
    func changedLines(ofPair pair: Int) -> [(old: Range<Int>, new: Range<Int>)] { pairs[pair].changes }

    // MARK: Selection

    /// The lines that stand opposite selected ones in the same changes; both by hunk, as places among its shown lines.
    func opposite(of selected: [Int: IndexSet]) -> [Int: IndexSet] {
        var result: [Int: IndexSet] = [:]
        for (hunk, places) in selected {
            guard let pair = pair(ofHunk: hunk) else { continue }
            let opposite = ChangedRange.opposite(of: places, in: pairs[pair].ranges)
            if !opposite.isEmpty { result[hunk] = opposite }
        }
        return result
    }

    /// The lines of one side's column at places among the shown lines of hunks.
    func lines(at places: [Int: IndexSet], on side: DiffColumn.Side) -> IndexSet {
        var lines = IndexSet()
        for (hunk, places) in places {
            guard let pair = pair(ofHunk: hunk) else { continue }
            let block = column(side).blocks[pair]
            places.compactMap(block.line(atPlace:)).forEach { lines.insert($0) }
        }
        return lines
    }

    private func pair(ofHunk hunk: Int) -> Int? {
        Ascending.last(new.blocks.count) { new.blocks[$0].hunk! <= hunk }.flatMap { new.blocks[$0].hunk == hunk ? $0 : nil }
    }
}

extension DiffSides {
    @MainActor
    struct Builder {
        private var old: DiffColumn.Builder
        private var new: DiffColumn.Builder
        private(set) var pairs: [Pair] = []

        init(files: [DiffFile]) {
            old = DiffColumn.Builder(files: files, side: .old)
            new = DiffColumn.Builder(files: files, side: .new)
        }

        /// Appends the shown `lines` of a hunk to both sides; returns how many rows the longer one takes without wrapping.
        mutating func append(_ lines: [DiffLine], of hunk: DiffText.Hunk, at index: Int, room: Int, joinsPrevious: Bool) -> Int {
            old.appendSpacer()
            new.appendSpacer()
            let ranges = ChangedRange.ranges(in: lines)
            var changes: [(old: Range<Int>, new: Range<Int>)] = []
            // Before a range both sides have its context lines and what earlier ranges have on that side.
            var context = 0
            var (oldLine, newLine) = (old.lineCount, new.lineCount)
            for range in ranges {
                oldLine += range.removed.lowerBound - context
                newLine += range.removed.lowerBound - context
                changes.append((oldLine..<(oldLine + range.removed.count), newLine..<(newLine + range.added.count)))
                oldLine += range.removed.count
                newLine += range.added.count
                context = range.added.upperBound
            }
            let start = (old: old.lineCount, new: new.lineCount)
            old.append(lines, of: hunk.file, hunk: hunk, at: index, joinsPrevious: joinsPrevious)
            new.append(lines, of: hunk.file, hunk: hunk, at: index, joinsPrevious: joinsPrevious)
            for change in changes {
                if change.old.isEmpty { old.addRule(at: change.old.lowerBound, Theme.moss) }
                if change.new.isEmpty { new.addRule(at: change.new.lowerBound, Theme.persimmon) }
            }
            pairs.append(Pair(room: room, ranges: ranges, changes: changes))
            return max(old.lineCount - start.old, new.lineCount - start.new)
        }

        /// Nil without any hunk side by side.
        mutating func build() -> DiffSides? {
            guard !pairs.isEmpty else { return nil }
            old.appendSpacer()
            new.appendSpacer()
            return DiffSides(old: old.build(), new: new.build(), pairs: pairs)
        }
    }
}

/// How the shorter version of a hunk waits while a range that is longer on the other side passes the top of the view, so what follows the range stands side by side again.
struct DiffSlide {
    private struct Step {
        /// The change's lines on the longer version.
        let start: CGFloat
        let end: CGFloat
        /// How far the shorter version is behind above and below the change.
        let before: CGFloat
        let after: CGFloat
    }

    /// The version that waits.
    let side: DiffColumn.Side
    /// How much taller the longer version is.
    private let room: CGFloat
    private let steps: [Step]

    init(heights: (old: CGFloat, new: CGFloat), changes: [DiffSides.Change]) {
        let waitsOld = heights.old < heights.new
        side = waitsOld ? .old : .new
        room = abs(heights.old - heights.new)
        steps = changes.map { change in
            let (long, start, otherStart) = waitsOld ? (change.new, change.newStart, change.oldStart) : (change.old, change.oldStart, change.newStart)
            let other = waitsOld ? change.old : change.new
            return Step(start: start, end: start + long, before: start - otherStart, after: start + long - otherStart - other)
        }
    }

    /// How far down the shorter version is moved when `y` of the longer one is at the line where ranges wait.
    /// It moves at most as fast as the text scrolls: where a later change needs it further up again, it starts to catch up early.
    func shift(at y: CGFloat) -> CGFloat {
        guard room > 0 else { return 0 }
        var shift: CGFloat = 0
        for step in steps {
            if step.end <= y {
                shift = step.after
            } else {
                if step.start <= y { shift = step.before + min(y - step.start, max(step.after - step.before, 0)) }
                break
            }
        }
        for step in steps where step.end > y { shift = min(shift, step.after + step.end - y) }
        return min(max(shift, 0), room)
    }
}

import Foundation

/// Where every line of a text starts and how tall it is: the one source for whatever stands beside the text or scrolls to a line.
/// A line takes one row, or several where it wraps; all rows are equally tall. Only spacers, lines that stand for something other than text, have heights of their own.
public struct LinePositions: Equatable, Sendable {
    /// A place in the text that stays the same when lines wrap at another width.
    public struct Place: Equatable, Sendable {
        /// The line at the place; the line count for a place below the last line.
        fileprivate let line: Int
        /// How far down the line, as a share of its height.
        fileprivate let share: CGFloat
        /// The distance from the text for a place outside it: negative above the first line, positive below the last.
        fileprivate let outside: CGFloat
    }

    public let lineCount: Int
    /// The width the lines were wrapped at; nil where they do not wrap.
    public let wrapWidth: CGFloat?
    private let rowHeight: CGFloat
    /// The row each line starts with, then the number of rows; nil while every line takes one row, so a text that does not wrap costs nothing however long it is.
    private let firstRows: [Int]?
    /// The lines with a height of their own, ascending, and by how much each of them and those above it are together taller than one row each.
    private let spacers: [Int]
    private let spacerSums: [CGFloat]

    /// Lines of one row each.
    public init(lineCount: Int, rowHeight: CGFloat) {
        self.init(lineCount: lineCount, rowHeight: rowHeight, wrapWidth: nil, firstRows: nil, spacers: [], spacerSums: [])
    }

    private init(lineCount: Int, rowHeight: CGFloat, wrapWidth: CGFloat?, firstRows: [Int]?, spacers: [Int], spacerSums: [CGFloat]) {
        self.lineCount = lineCount
        self.rowHeight = rowHeight
        self.wrapWidth = wrapWidth
        self.firstRows = firstRows
        self.spacers = spacers
        self.spacerSums = spacerSums
    }

    /// Lines that take the given numbers of rows at `wrapWidth`.
    public init(rowCounts: [Int], rowHeight: CGFloat, wrapWidth: CGFloat) {
        var firstRows = [0]
        firstRows.reserveCapacity(rowCounts.count + 1)
        for count in rowCounts { firstRows.append(firstRows[firstRows.count - 1] + count) }
        self.init(lineCount: rowCounts.count, rowHeight: rowHeight, wrapWidth: wrapWidth, firstRows: firstRows, spacers: [], spacerSums: [])
    }

    public var height: CGFloat { y(ofLine: lineCount) }

    /// The same lines with heights of their own for some lines of one row, given in ascending order.
    public func with(spacers: [(line: Int, height: CGFloat)]) -> LinePositions {
        var sum: CGFloat = 0
        let sums = spacers.map { spacer in
            sum += spacer.height - rowHeight
            return sum
        }
        return LinePositions(lineCount: lineCount, rowHeight: rowHeight, wrapWidth: wrapWidth, firstRows: firstRows, spacers: spacers.map(\.line), spacerSums: sums)
    }

    /// The positions after an edit of a text without spacers that put lines of `rowCounts` rows in the place of `lines`.
    public func replacing(_ lines: Range<Int>, withRowCounts rowCounts: [Int]) -> LinePositions {
        guard var firstRows else { return LinePositions(lineCount: lineCount - lines.count + rowCounts.count, rowHeight: rowHeight) }
        var row = firstRows[lines.lowerBound]
        let ends = rowCounts.map { count in
            row += count
            return row
        }
        let change = row - firstRows[lines.upperBound]
        if change != 0 { for line in (lines.upperBound + 1)..<max(firstRows.count, lines.upperBound + 1) { firstRows[line] += change } }
        firstRows.replaceSubrange((lines.lowerBound + 1)..<(lines.upperBound + 1), with: ends)
        return LinePositions(lineCount: firstRows.count - 1, rowHeight: rowHeight, wrapWidth: wrapWidth, firstRows: firstRows, spacers: [], spacerSums: [])
    }

    /// How many spacers are above `line`.
    private func spacerCount(above line: Int) -> Int {
        var low = 0
        var high = spacers.count
        while low < high {
            let middle = (low + high) / 2
            if spacers[middle] < line { low = middle + 1 } else { high = middle }
        }
        return low
    }

    public func isSpacer(_ line: Int) -> Bool {
        let index = spacerCount(above: line)
        return index < spacers.count && spacers[index] == line
    }

    public func rowCount(ofLine line: Int) -> Int {
        guard (0..<lineCount).contains(line) else { return 0 }
        guard let firstRows else { return 1 }
        return firstRows[line + 1] - firstRows[line]
    }

    /// The top of a line's first row; the line after the last starts where the text ends.
    public func y(ofLine line: Int) -> CGFloat {
        let line = min(max(line, 0), lineCount)
        let spacerCount = spacerCount(above: line)
        return CGFloat(firstRows?[line] ?? line) * rowHeight + (spacerCount > 0 ? spacerSums[spacerCount - 1] : 0)
    }

    public func height(ofLine line: Int) -> CGFloat {
        guard (0..<lineCount).contains(line) else { return 0 }
        return isSpacer(line) ? y(ofLine: line + 1) - y(ofLine: line) : CGFloat(rowCount(ofLine: line)) * rowHeight
    }

    public func height(ofLines lines: Range<Int>) -> CGFloat { y(ofLine: lines.upperBound) - y(ofLine: lines.lowerBound) }

    /// The line at `y`; the first line above the text and the last one below it.
    public func line(at y: CGFloat) -> Int {
        guard lineCount > 0, y > 0 else { return 0 }
        guard y < height else { return lineCount - 1 }
        if firstRows == nil, spacers.isEmpty { return min(Int(y / rowHeight), lineCount - 1) }
        var low = 0
        var high = lineCount - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if self.y(ofLine: middle) <= y { low = middle } else { high = middle - 1 }
        }
        return low
    }

    public func place(at y: CGFloat) -> Place {
        if y < 0 { return Place(line: 0, share: 0, outside: y) }
        if y >= height { return Place(line: lineCount, share: 0, outside: y - height) }
        let line = self.line(at: y)
        return Place(line: line, share: (y - self.y(ofLine: line)) / height(ofLine: line), outside: 0)
    }

    public func y(of place: Place) -> CGFloat {
        y(ofLine: place.line) + place.share * height(ofLine: place.line) + place.outside
    }
}

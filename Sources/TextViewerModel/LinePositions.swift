import Foundation

/// Where every line of a text starts and how tall it is: the one source for whatever stands beside the text or scrolls to a line.
/// A line takes one row, or several where it wraps; all rows are equally tall.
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

    /// Lines of one row each.
    public init(lineCount: Int, rowHeight: CGFloat) {
        self.lineCount = lineCount
        self.rowHeight = rowHeight
        wrapWidth = nil
        firstRows = nil
    }

    /// Lines that take the given numbers of rows at `wrapWidth`.
    public init(rowCounts: [Int], rowHeight: CGFloat, wrapWidth: CGFloat) {
        lineCount = rowCounts.count
        self.wrapWidth = wrapWidth
        self.rowHeight = rowHeight
        var firstRows = [0]
        firstRows.reserveCapacity(rowCounts.count + 1)
        for count in rowCounts { firstRows.append(firstRows[firstRows.count - 1] + count) }
        self.firstRows = firstRows
    }

    public var height: CGFloat { y(ofLine: lineCount) }

    public func rowCount(ofLine line: Int) -> Int {
        guard (0..<lineCount).contains(line) else { return 0 }
        guard let firstRows else { return 1 }
        return firstRows[line + 1] - firstRows[line]
    }

    /// The top of a line's first row; the line after the last starts where the text ends.
    public func y(ofLine line: Int) -> CGFloat {
        let line = min(max(line, 0), lineCount)
        return CGFloat(firstRows?[line] ?? line) * rowHeight
    }

    public func height(ofLine line: Int) -> CGFloat { CGFloat(rowCount(ofLine: line)) * rowHeight }

    /// The line at `y`; the first line above the text and the last one below it.
    public func line(at y: CGFloat) -> Int {
        guard lineCount > 0, y > 0 else { return 0 }
        guard y < height else { return lineCount - 1 }
        let row = Int(y / rowHeight)
        guard let firstRows else { return min(row, lineCount - 1) }
        var low = 0
        var high = lineCount - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if firstRows[middle] <= row { low = middle } else { high = middle - 1 }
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

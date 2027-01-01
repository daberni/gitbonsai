import AppKit
import CodeEditTextView
import TextViewerModel

/// A line in view, in the viewer's coordinates.
struct TextViewerLine {
    let line: Int
    let y: CGFloat
    let height: CGFloat
    /// Those in view, from the top: one, or several where the line wraps.
    let rows: [TextViewerRow]
}

struct TextViewerRow {
    /// The row's characters in the text, without the line break.
    let range: NSRange
    /// In the viewer's coordinates.
    let y: CGFloat
    let height: CGFloat
    /// Whether the line ends here instead of going on in a row below.
    let endsLine: Bool
    let fragment: LineFragment
}

@MainActor
extension LinePositions {
    /// The lines of `document` in the viewer's font, wrapped at `width`, without laying the text out. The rows must be the ones CodeEditTextView draws, so its own typesetter counts them where the text is more than plain ASCII; for that, which is most of any source file, the same rule is worked out in columns, since every step of a resize counts all lines anew.
    init(_ document: TextDocument, wrappedAt width: CGFloat) {
        self.init(rowCounts: Self.rowCounts(ofLines: 0..<document.lineCount, of: document, wrappedAt: width), rowHeight: Theme.TextViewer.lineHeight, wrapWidth: width)
    }

    /// The positions after an edit that made `newLines` of `document` out of `oldLines`; only those are counted.
    func replacing(_ oldLines: Range<Int>, with newLines: Range<Int>, of document: TextDocument) -> LinePositions {
        replacing(oldLines, withRowCounts: wrapWidth.map { Self.rowCounts(ofLines: newLines, of: document, wrappedAt: $0) } ?? Array(repeating: 1, count: newLines.count))
    }

    private static func rowCounts(ofLines lines: Range<Int>, of document: TextDocument, wrappedAt width: CGFloat) -> [Int] {
        guard let first = lines.first, let last = lines.last else { return [] }
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.mono]
        let advance = NSAttributedString(string: "0", attributes: attributes).size().width
        let tabWidth = NSAttributedString(string: "\t", attributes: attributes).size().width
        let display = TextLine.DisplayData(maxWidth: width, lineHeightMultiplier: 1, estimatedLineHeight: Theme.TextViewer.lineHeight, breakStrategy: .word)
        let whole = document.range(ofLines: first...last)
        let start = whole.location
        var units = [UInt16](repeating: 0, count: whole.length)
        (document.text as NSString).getCharacters(&units, range: whole)
        let typesetter = Typesetter()
        /// The lengths of the rows `text` breaks into.
        func typeset(_ text: ArraySlice<UInt16>) -> [Int] {
            typesetter.typeset(NSAttributedString(string: String(decoding: text, as: UTF16.self), attributes: attributes), documentRange: NSRange(location: 0, length: text.count), displayData: display, markedRanges: nil)
            return typesetter.lineFragments.map(\.range.length)
        }
        return lines.map { line in
            let range = document.range(ofLine: line)
            return rowCount(of: units[(range.location - start)..<(range.upperBound - start)], width: width, advance: advance, tabWidth: tabWidth, typeset: typeset)
        }
    }

    /// The rows of a line. Printable ASCII, whose characters are all equally wide, breaks by CodeEditTextView's rule: a row ends after the last space or punctuation mark among its last 100 characters, or where it is full. Where other characters follow, `typeset` breaks the next few rows, so a single one in a minified file does not take typesetting all of it.
    private nonisolated static func rowCount(of line: ArraySlice<UInt16>, width: CGFloat, advance: CGFloat, tabWidth: CGFloat, typeset: (ArraySlice<UInt16>) -> [Int]) -> Int {
        // Such as the character of a spacer.
        guard line.count > 1 else { return 1 }
        // Even with every tab at its widest.
        let tabs = line.count { $0 == 0x09 }
        if CGFloat(line.count - tabs) * advance + CGFloat(tabs) * tabWidth <= width, line.allSatisfy({ plain.contains($0) || $0 == 0x09 }) { return 1 }
        let columns = Int(width / advance)
        var rows = 0
        var start = line.startIndex
        while start < line.endIndex {
            let full = min(start + columns, line.endIndex)
            // With the character after the row, which may join its last one.
            if line[start..<min(full + 1, line.endIndex)].allSatisfy(plain.contains) {
                rows += 1
                guard full < line.endIndex else { break }
                let first = max(start + 2, full - 98)
                var end = full
                while end > first, !breaksAfter[Int(line[end - 1])] { end -= 1 }
                start = breaksAfter[Int(line[end - 1])] ? end : full
            } else {
                var end = min(start + 2 * columns, line.endIndex)
                if end < line.endIndex, UTF16.isTrailSurrogate(line[end]) { end -= 1 }
                let lengths = typeset(line[start..<end])
                guard end < line.endIndex else { return rows + lengths.count }
                // The last one may go on past what was typeset.
                let complete = lengths.dropLast()
                rows += max(complete.count, 1)
                start += complete.isEmpty ? end - start : complete.reduce(0, +)
            }
        }
        return rows
    }

    private nonisolated static let plain: ClosedRange<UInt16> = 0x20...0x7E

    /// Whether a row may end after each ASCII character.
    private nonisolated static let breaksAfter = (0..<UInt8(0x80)).map { CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).contains(Unicode.Scalar($0)) }
}

extension TextLayoutManager {
    /// Gives the lines whose number of rows changed their new height.
    func takeHeights(from positions: LinePositions, replacing before: LinePositions) {
        for line in 0..<positions.lineCount where positions.height(ofLine: line) != before.height(ofLine: line) {
            guard take(positions.height(ofLine: line), ofLine: line) else { break }
        }
        setNeedsLayout()
    }

    /// Gives the lines of an edit their height.
    func takeHeights(ofLines lines: Range<Int>, from positions: LinePositions) {
        for line in lines {
            guard take(positions.height(ofLine: line), ofLine: line) else { break }
        }
        setNeedsLayout()
    }

    /// False past the last line.
    private func take(_ height: CGFloat, ofLine line: Int) -> Bool {
        guard let position = lineStorage.getLine(atIndex: line) else { return false }
        let change = height - position.height
        if change != 0 { lineStorage.update(atOffset: position.range.location, delta: 0, deltaHeight: change) }
        return true
    }

    /// Gives lines of text that keep room for something else their new height.
    func takeHeights(ofSpacers spacers: [(line: Int, height: CGFloat)]) {
        for spacer in spacers {
            guard take(spacer.height, ofLine: spacer.line) else { break }
        }
    }
}

/// What CodeEditTextView asks about the lines it lays out and draws.
@MainActor
final class TextViewerRenderer: @preconcurrency TextLayoutManagerRenderDelegate {
    /// The height of the spacer line that starts at an offset, nil for a line of text.
    var spacerHeight: (Int) -> CGFloat? = { _ in nil }
    var colours: (NSRange) -> [(range: NSRange, color: NSColor)] = { _ in [] }

    func prepareForDisplay(textLine: TextLine, displayData: TextLine.DisplayData, range: NSRange, stringRef: NSTextStorage, markedRanges: MarkedRanges?, attachments: [AnyTextAttachment]) {
        textLine.prepareForDisplay(displayData: displayData, range: range, stringRef: stringRef, markedRanges: markedRanges, attachments: attachments)
        guard let height = spacerHeight(range.location), let row = textLine.lineFragments.first else { return }
        row.data.scaledHeight = height
        textLine.lineFragments.update(atOffset: 0, delta: 0, deltaHeight: height - row.height)
    }

    /// The character of a spacer only stands for its room.
    func foregroundColors(in range: NSRange) -> [(range: NSRange, color: NSColor)] {
        spacerHeight(range.location) == nil ? colours(range) : [(range, .clear)]
    }
}

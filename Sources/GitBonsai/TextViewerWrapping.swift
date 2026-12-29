import AppKit
import CodeEditTextView
import TextViewerModel

/// A line in view, in the viewer's coordinates.
struct TextViewerLine {
    let line: Int
    let y: CGFloat
    let height: CGFloat
    /// From the top: one, or several where the line wraps.
    let rows: [TextViewerRow]
}

struct TextViewerRow {
    /// The row's characters in the text, without the line break.
    let range: NSRange
    /// In the viewer's coordinates.
    let y: CGFloat
    let height: CGFloat
    let fragment: LineFragment
}

@MainActor
extension LinePositions {
    /// The lines of `document` in the viewer's font, wrapped at `width`, without laying the text out. The rows must be the ones CodeEditTextView draws, so its own typesetter counts them where a line holds more than plain ASCII; for that, which is most of any source file, the same rule is worked out in columns, since every step of a resize counts all lines anew.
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
        let text = document.text as NSString
        let start = document.lineStarts[first]
        let utf16 = document.text.utf16
        let lower = utf16.index(utf16.startIndex, offsetBy: start)
        let units = Array(utf16[lower..<utf16.index(lower, offsetBy: document.range(ofLine: last).upperBound - start)])
        let typesetter = Typesetter()
        return lines.map { line in
            let range = document.range(ofLine: line)
            if let rows = rowCount(ofPlain: units[(range.location - start)..<(range.upperBound - start)], width: width, advance: advance, tabWidth: tabWidth) { return rows }
            typesetter.typeset(NSAttributedString(string: text.substring(with: range), attributes: attributes), documentRange: NSRange(location: 0, length: range.length), displayData: display, markedRanges: nil)
            return max(typesetter.lineFragments.count, 1)
        }
    }

    /// The rows of a line of printable ASCII, whose characters are all equally wide, by CodeEditTextView's rule: a row ends after the last space or punctuation mark among its last 100 characters, or where it is full. nil for a line with other characters, or with tabs unless it takes one row even with every tab at its widest.
    private nonisolated static func rowCount(ofPlain line: ArraySlice<UInt16>, width: CGFloat, advance: CGFloat, tabWidth: CGFloat) -> Int? {
        // Such as the character of a spacer.
        guard line.count > 1 else { return 1 }
        var tabs = 0
        for character in line {
            if character == 0x09 { tabs += 1 } else if !(0x20...0x7E).contains(character) { return nil }
        }
        if CGFloat(line.count - tabs) * advance + CGFloat(tabs) * tabWidth <= width { return 1 }
        guard tabs == 0 else { return nil }
        let columns = Int(width / advance)
        var rows = 1
        var start = line.startIndex
        while line.endIndex - start > columns {
            let full = start + columns
            let first = max(start + 2, full - 98)
            var end = full
            while end > first, !breaksAfter[Int(line[end - 1])] { end -= 1 }
            start = breaksAfter[Int(line[end - 1])] ? end : full
            rows += 1
        }
        return rows
    }

    /// Whether a row may end after each ASCII character.
    private nonisolated static let breaksAfter = (0..<UInt8(0x80)).map { CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).contains(Unicode.Scalar($0)) }
}

extension TextLayoutManager {
    /// Gives the lines whose number of rows changed their new height.
    func takeHeights(from positions: LinePositions, replacing before: LinePositions) {
        for line in 0..<positions.lineCount where positions.height(ofLine: line) != before.height(ofLine: line) {
            guard takeHeight(ofLine: line, from: positions) else { break }
        }
        setNeedsLayout()
    }

    /// Gives the lines of an edit their height.
    func takeHeights(ofLines lines: Range<Int>, from positions: LinePositions) {
        for line in lines {
            guard takeHeight(ofLine: line, from: positions) else { break }
        }
        setNeedsLayout()
    }

    /// False past the last line.
    private func takeHeight(ofLine line: Int, from positions: LinePositions) -> Bool {
        guard let position = lineStorage.getLine(atIndex: line) else { return false }
        let change = positions.height(ofLine: line) - position.height
        if change != 0 { lineStorage.update(atOffset: position.range.location, delta: 0, deltaHeight: change) }
        return true
    }

    /// Gives lines of text that keep room for something else their new height.
    func takeHeights(ofSpacers spacers: [(line: Int, height: CGFloat)]) {
        for spacer in spacers {
            guard let position = lineStorage.getLine(atIndex: spacer.line) else { break }
            let change = spacer.height - position.height
            if change != 0 { lineStorage.update(atOffset: position.range.location, delta: 0, deltaHeight: change) }
        }
    }
}

/// Ends each row of a wrapped line where the row ends. CodeEditTextView 0.12.1 typesets every row after the first too long, by as many characters as stand before it (`Typesetter.layoutTextUntilLineBreak` passes the row's end as its length), so a row would also draw the start of the next one, and a click behind it would land there.
@MainActor
final class WrappedRowRenderer: @preconcurrency TextLayoutManagerRenderDelegate {
    /// Wrapped rows typeset to their own length, for widths and positions: Core Text goes through all of a `CTLine` to find the first one, which in a minified file takes seconds with the too long ones.
    private let rows = NSMapTable<LineFragment, CTLine>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    /// The height of the spacer line that starts at an offset, nil for a line of text.
    var spacerHeight: (Int) -> CGFloat? = { _ in nil }

    func prepareForDisplay(textLine: TextLine, displayData: TextLine.DisplayData, range: NSRange, stringRef: NSTextStorage, markedRanges: MarkedRanges?, attachments: [AnyTextAttachment]) {
        textLine.prepareForDisplay(displayData: displayData, range: range, stringRef: stringRef, markedRanges: markedRanges, attachments: attachments)
        if let height = spacerHeight(range.location), let row = textLine.lineFragments.first {
            row.data.scaledHeight = height
            textLine.lineFragments.update(atOffset: 0, delta: 0, deltaHeight: height - row.height)
        }
        guard textLine.lineFragments.count > 1 else { return }
        let typesetter = CTTypesetterCreateWithAttributedString(stringRef.attributedSubstring(from: range))
        for row in textLine.lineFragments {
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: row.range.location, length: row.range.length))
            row.data.width = CTLineGetTypographicBounds(line, nil, nil, nil)
            rows.setObject(line, forKey: row.data)
        }
    }

    func lineFragmentView(for lineFragment: LineFragment) -> LineFragmentView { WrappedRowView() }

    func characterXPosition(in lineFragment: LineFragment, for offset: Int) -> CGFloat {
        guard case .text(let whole)? = lineFragment.contents.first?.data else { return 0 }
        let line = rows.object(forKey: lineFragment) ?? whole
        return CTLineGetOffsetForStringIndex(line, CTLineGetStringRange(line).location + offset, nil)
    }
}

/// Cuts off what its row's text holds beyond the row (see `WrappedRowRenderer`).
private final class WrappedRowView: LineFragmentView {
    override func setLineFragment(_ newFragment: LineFragment, fragmentRange: NSRange, renderer: LineFragmentRenderer) {
        super.setLineFragment(newFragment, fragmentRange: fragmentRange, renderer: renderer)
        clipsToBounds = newFragment.contents.reduce(0) { $0 + $1.length } > fragmentRange.length
    }
}

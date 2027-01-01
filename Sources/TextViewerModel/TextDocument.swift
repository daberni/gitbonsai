import Foundation

/// A file's text as the viewer shows it: lines joined with LF, so a CR LF ending never shows as a character, and every line's start for line and column lookups.
/// How the bytes were decoded and which lines ended with CR LF stays on the document, also while it is edited, so an edited file can be written back with the ending of every line.
public struct TextDocument: Sendable {
    public enum Encoding: Sendable, Equatable {
        case utf8
        /// UTF-8 with a byte order mark, which is not part of the text.
        case utf8WithBOM
        case utf16LittleEndian
        case utf16BigEndian
        /// The bytes are not valid UTF-8 and were read as Windows Latin 1 so every byte shows; the viewer marks the file.
        case fallbackWindowsLatin1
    }

    /// The text shown: lines separated by LF, without a trailing LF for a final newline.
    public private(set) var text: String
    /// UTF-16 offset of each line's start in `text`; never empty.
    public private(set) var lineStarts: [Int]
    public let encoding: Encoding
    /// The lines that end with CR LF. A last line without a newline counts with the line above it, for the ending it gets once a line follows.
    public private(set) var carriageReturns: IndexSet
    /// The file had no newline after its last line.
    let endsWithoutNewline: Bool
    /// UTF-16 length of `text`.
    public private(set) var length: Int

    public var lineCount: Int { lineStarts.count }

    /// The last line has no newline after it; one typed at the end of the text takes its place.
    public var missingFinalNewline: Bool { endsWithoutNewline && text.utf8.last != 0x0A }

    /// Builds the document from lines that carry no ending of their own, such as the lines of a diff.
    public init(lines: [String], carriageReturns: IndexSet = [], missingFinalNewline: Bool = false, encoding: Encoding = .utf8) {
        self.init(text: lines.joined(separator: "\n"), carriageReturns: carriageReturns, missingFinalNewline: missingFinalNewline, encoding: encoding)
    }

    /// Decodes a file's bytes: UTF-8 (with or without BOM), UTF-16 with a BOM, otherwise Windows Latin 1 as the fallback that shows every byte.
    /// Works on the UTF-16 units once, since a 100k-line file must open within the budget; only LF ends a line, as for git, and a CR right before it is left out of the text.
    public init(data: Data) {
        let (decoded, encoding) = Self.decode(data)
        var units = Array(decoded.utf16)
        let endsWithNewline = units.last == 0x0A
        if endsWithNewline { units.removeLast() }
        var line = 0
        var carriageReturns = IndexSet()
        var kept = 0
        for index in units.indices {
            let unit = units[index]
            if unit == 0x0A {
                if kept > 0, units[kept - 1] == 0x0D {
                    carriageReturns.insert(line)
                    kept -= 1
                }
                line += 1
            }
            units[kept] = unit
            kept += 1
        }
        if endsWithNewline, kept > 0, units[kept - 1] == 0x0D {
            carriageReturns.insert(line)
            kept -= 1
        } else if !endsWithNewline, carriageReturns.contains(line - 1) {
            carriageReturns.insert(line)
        }
        let text = carriageReturns.isEmpty && !endsWithNewline ? decoded : String(decoding: units[..<kept], as: UTF16.self)
        self.init(text: text, carriageReturns: carriageReturns, missingFinalNewline: !endsWithNewline && !decoded.isEmpty, encoding: encoding)
    }

    private init(text: String, carriageReturns: IndexSet, missingFinalNewline: Bool, encoding: Encoding) {
        var starts = [0]
        var offset = 0
        for unit in text.utf16 {
            offset += 1
            if unit == 0x0A { starts.append(offset) }
        }
        self.text = text
        length = offset
        lineStarts = starts
        self.carriageReturns = carriageReturns
        endsWithoutNewline = missingFinalNewline
        self.encoding = encoding
    }

    static func decode(_ data: Data) -> (String, Encoding) {
        let bytes = [UInt8](data.prefix(3))
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]), let text = String(data: data.dropFirst(3), encoding: .utf8) { return (text, .utf8WithBOM) }
        if bytes.starts(with: [0xFF, 0xFE]), let text = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) { return (text, .utf16LittleEndian) }
        if bytes.starts(with: [0xFE, 0xFF]), let text = String(data: data.dropFirst(2), encoding: .utf16BigEndian) { return (text, .utf16BigEndian) }
        if let text = String(data: data, encoding: .utf8) { return (text, .utf8) }
        return (String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self), .fallbackWindowsLatin1)
    }

    // MARK: Line breaks

    /// Whether the text holds a character other than LF at which AppKit breaks a line; the document counts lines at LF alone.
    public static func hasForeignLineBreaks(_ text: String) -> Bool {
        text.utf16.contains(where: isForeignLineBreak)
    }

    /// The text with every line break, such as CR LF, as an LF.
    public static func withLineFeeds(_ text: String) -> String {
        guard hasForeignLineBreaks(text) else { return text }
        var units: [UInt16] = []
        var previous: UInt16 = 0
        for unit in text.utf16 {
            if !(unit == 0x0A && previous == 0x0D) { units.append(isForeignLineBreak(unit) ? 0x0A : unit) }
            previous = unit
        }
        return String(decoding: units, as: UTF16.self)
    }

    private static func isForeignLineBreak(_ unit: UInt16) -> Bool {
        unit == 0x0D || unit == 0x85 || unit == 0x2028 || unit == 0x2029
    }

    // MARK: Editing

    /// Puts `string`, whose lines end with LF, in the place of a UTF-16 range. Only the lines it changes are counted again; they keep their endings by order, and an added line ends like the line above it, or the one below at the start.
    public mutating func replace(_ range: NSRange, with string: String) -> TextEdit {
        let start = position(atOffset: range.location)
        let oldEnd = position(atOffset: NSMaxRange(range))
        let units = text.utf16
        let lower = units.index(units.startIndex, offsetBy: range.location)
        let startsAtLineEnd = range.location == self.range(ofLine: start.line).upperBound
        text.replaceSubrange(lower..<units.index(lower, offsetBy: range.length), with: string)
        var starts: [Int] = []
        var offset = range.location
        for unit in string.utf16 {
            offset += 1
            if unit == 0x0A { starts.append(offset) }
        }
        let change = offset - NSMaxRange(range)
        length += change
        if change != 0 { for line in (oldEnd.line + 1)..<max(lineStarts.count, oldEnd.line + 1) { lineStarts[line] += change } }
        lineStarts.replaceSubrange((start.line + 1)..<(oldEnd.line + 1), with: starts)

        let newEnd = position(atOffset: offset)
        var oldLines = start.line..<(oldEnd.line + 1)
        var newLines = start.line..<(newEnd.line + 1)
        if oldEnd.column == 0, newEnd.column == 0 {
            oldLines = oldLines.dropLast()
            newLines = newLines.dropLast()
        }
        if startsAtLineEnd, range.location == self.range(ofLine: start.line).upperBound, !oldLines.isEmpty, !newLines.isEmpty {
            oldLines = oldLines.dropFirst()
            newLines = newLines.dropFirst()
        }
        let edit = TextEdit(range: range, newLength: offset - range.location, start: start, oldEnd: oldEnd, newEnd: newEnd, oldLines: oldLines, newLines: newLines)
        carry(carriageReturns, over: edit)
        return edit
    }

    private mutating func carry(_ old: IndexSet, over edit: TextEdit) {
        carriageReturns = edit.moved(old)
        for (offset, line) in edit.newLines.enumerated() {
            let hasCarriageReturn = offset < edit.oldLines.count || line == 0 ? old.contains(edit.oldLines.lowerBound + offset) : carriageReturns.contains(line - 1)
            if hasCarriageReturn { carriageReturns.insert(line) }
        }
    }

    // MARK: Lines and columns

    /// The line that holds a UTF-16 offset; an offset at a line's LF belongs to that line.
    public func line(atOffset offset: Int) -> Int {
        var low = 0
        var high = lineStarts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if lineStarts[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// The UTF-16 range of a line without its LF.
    public func range(ofLine line: Int) -> NSRange {
        let start = lineStarts[line]
        let end = line + 1 < lineStarts.count ? lineStarts[line + 1] - 1 : length
        return NSRange(location: start, length: end - start)
    }

    /// The UTF-16 range from the start of the first of these lines to the end of the last, without its LF.
    public func range(ofLines lines: ClosedRange<Int>) -> NSRange {
        range(ofLine: lines.lowerBound).union(range(ofLine: lines.upperBound))
    }

    public func position(atOffset offset: Int) -> TextPosition {
        let line = line(atOffset: offset)
        return TextPosition(line: line, column: offset - lineStarts[line])
    }

    public func selection(of range: NSRange) -> TextSelection {
        TextSelection(start: position(atOffset: range.location), end: position(atOffset: NSMaxRange(range)))
    }
}

/// A place in the text: zero-based line and UTF-16 column.
public struct TextPosition: Sendable, Hashable, Comparable {
    public let line: Int
    public let column: Int

    public init(line: Int, column: Int) {
        self.line = line
        self.column = column
    }

    public static func < (lhs: TextPosition, rhs: TextPosition) -> Bool {
        (lhs.line, lhs.column) < (rhs.line, rhs.column)
    }
}

/// One replacement in a text: where it was, and where it ended before and after.
public struct TextEdit: Sendable {
    /// The replaced characters in the text before, in UTF-16 units like all lengths here.
    public let range: NSRange
    public let newLength: Int
    public let start: TextPosition
    public let oldEnd: TextPosition
    public let newEnd: TextPosition

    /// The lines the edit replaced, as they counted before it, and those in their place, as they count after it. A line whose text stayed is in neither, such as the one a new line is added behind.
    public let oldLines: Range<Int>
    public let newLines: Range<Int>

    /// Where lines of the text before are now, without those the edit replaced.
    public func moved(_ lines: IndexSet) -> IndexSet {
        var lines = lines
        lines.remove(integersIn: oldLines)
        lines.shift(startingAt: oldLines.upperBound, by: newLines.count - oldLines.count)
        return lines
    }
}

/// A selected stretch of text from `start` up to, not including, `end`.
public struct TextSelection: Sendable, Hashable {
    public let start: TextPosition
    public let end: TextPosition

    public init(start: TextPosition, end: TextPosition) {
        self.start = min(start, end)
        self.end = max(start, end)
    }

    public var isEmpty: Bool { start == end }

    /// The lines the selection touches; a selection that ends at the very start of a line leaves that line out, as when whole lines are dragged over.
    public var lines: ClosedRange<Int> {
        let last = end.column == 0 && end.line > start.line ? end.line - 1 : end.line
        return start.line...last
    }
}

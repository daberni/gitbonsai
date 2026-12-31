import GitBonsaiCore
import AppKit
import GitEngine
import TextViewerModel

/// The files of a diff laid out as one text: which line of it is which line of a diff, and which only keeps room for a view, such as a file's or hunk's header.
/// A file that compares its versions side by side has room in this text for each hunk; `sides` holds the lines that stand there.
@MainActor
struct DiffText {
    /// What stands in the room a spacer line keeps.
    enum Part {
        /// Between two files.
        case space
        case header
        case notice(String)
        case hunk(Int)
        case gap(Int, DiffGaps.Direction)
        /// Images or a message in place of the lines.
        case placeholder
        /// The two versions of a hunk, an index into the pairs of `sides`.
        case sides(Int)
    }

    struct Spacer {
        let line: Int
        fileprivate(set) var height: CGFloat
        let file: Int
        let part: Part
        /// Whether it is as tall as the view.
        let fillsView: Bool
    }

    /// A hunk of any of the files, in the order of the text.
    struct Hunk {
        let file: Int
        /// The hunk's index in its file's diff.
        let index: Int
        /// The line it starts with: that of its header, or its first one within a whole file.
        let line: Int
        /// Within a whole file it has no header and cannot be staged.
        let hasHeader: Bool
    }

    let files: [DiffFile]
    /// The text itself, across the whole width.
    let main: DiffColumn
    /// The versions that stand side by side; nil while no file shows them.
    let sides: DiffSides?
    private(set) var spacers: [Spacer]
    let hunks: [Hunk]
    /// The first line of each file; from the second file on it keeps the space above the header.
    let starts: [Int]
    /// Whether the text shows a blame in place of the changes.
    let showsBlame: Bool
    /// Whether the view is wide enough for two versions side by side.
    let fitsSides: Bool

    /// `viewHeight` is the room below a file's pinned header; without `fitsSides` no file shows its versions side by side.
    init(_ files: [DiffFile], viewHeight: CGFloat, fitsSides: Bool) {
        self.files = files
        self.fitsSides = fitsSides
        showsBlame = files.contains(where: \.showsBlame)
        var main = DiffColumn.Builder(files: files, side: nil)
        var sides = DiffSides.Builder(files: files)
        var spacers: [Spacer] = []
        var hunks: [Hunk] = []
        var starts: [Int] = []
        func append(_ part: Part, _ height: CGFloat?, of file: Int) {
            spacers.append(Spacer(line: main.lineCount, height: height ?? viewHeight, file: file, part: part, fillsView: height == nil))
            main.appendSpacer()
        }
        for (index, file) in files.enumerated() {
            starts.append(main.lineCount)
            // The first file's header has its place above the text.
            if index > 0 {
                append(.space, Theme.Diff.stackedGap, of: index)
                append(.header, Theme.Diff.headerHeight, of: index)
            }
            switch file.content {
            case .images:
                append(.placeholder, nil, of: index)
            case .message:
                append(.placeholder, files.count == 1 ? nil : Theme.Diff.stackedEmptyHeight, of: index)
            case .wholeFile:
                file.notices.forEach { append(.notice($0), Theme.Diff.noticeHeight, of: index) }
                let first = main.lineCount
                main.append(file.wholeFileLines, of: index)
                hunks += file.hunkStarts.map { Hunk(file: index, index: $0.hunk, line: first + $0.line, hasHeader: false) }
            case .hunks:
                file.notices.forEach { append(.notice($0), Theme.Diff.noticeHeight, of: index) }
                let hidden = file.gaps.hidden
                for hunk in file.diff?.hunks.indices ?? 0..<0 {
                    hunks.append(Hunk(file: index, index: hunk, line: main.lineCount, hasHeader: true))
                    append(.hunk(hunks.count - 1), Theme.Diff.hunkHeight, of: index)
                    // Each hunk grows up from a row between its header and first line, and down from a row after its last line.
                    if hidden.indices.contains(hunk), hidden[hunk] != 0 { append(.gap(hunk, .up), Theme.Diff.gapHeight, of: index) }
                    let lines = file.shownLines(ofHunk: hunk)
                    let joinsPrevious = hunk > 0 && hidden.indices.contains(hunk) && hidden[hunk] == 0
                    if fitsSides, file.comparesSides {
                        let rows = sides.append(lines, of: hunks[hunks.count - 1], at: hunks.count - 1, room: main.lineCount, joinsPrevious: joinsPrevious)
                        append(.sides(sides.pairs.count - 1), CGFloat(rows) * Theme.TextViewer.lineHeight, of: index)
                    } else {
                        main.append(lines, of: index, hunk: hunks[hunks.count - 1], at: hunks.count - 1, joinsPrevious: joinsPrevious)
                    }
                    if hidden.indices.contains(hunk + 1), hidden[hunk + 1] != 0 { append(.gap(hunk + 1, .down), Theme.Diff.gapHeight, of: index) }
                }
            }
        }
        self.main = main.build()
        self.sides = sides.build()
        self.spacers = spacers
        self.hunks = hunks
        self.starts = starts
    }

    /// Follows a new height of the view; false when nothing depends on it.
    mutating func fit(viewHeight: CGFloat) -> Bool {
        let filling = spacers.indices.filter { spacers[$0].fillsView && spacers[$0].height != viewHeight }
        for index in filling { spacers[index].height = viewHeight }
        return !filling.isEmpty
    }

    /// Takes the height of each pair of sides; false when it is the same.
    mutating func fit(sides heights: [CGFloat]) -> Bool {
        var changed = false
        for index in spacers.indices {
            guard case .sides(let pair) = spacers[index].part, spacers[index].height != heights[pair] else { continue }
            spacers[index].height = heights[pair]
            changed = true
        }
        return changed
    }

    /// The only file shown has no lines; its images or message fill the view.
    var isPlaceholder: Bool {
        guard files.count == 1, case .placeholder? = spacers.first?.part else { return false }
        return true
    }

    /// Whether the text and the room in it are the same, so a view that shows `other` can stay as it is. The room for two sides follows from their lines.
    func hasSameLines(as other: DiffText) -> Bool {
        let hasSameSpacers = spacers.count == other.spacers.count && zip(spacers, other.spacers).allSatisfy { own, other in
            if case .sides = own.part, case .sides = other.part { return own.line == other.line }
            return own.line == other.line && own.height == other.height
        }
        return showsBlame == other.showsBlame && hasSameFiles(as: other) && hasSameSpacers && hasSameText(as: other)
    }

    func hasSameFiles(as other: DiffText) -> Bool {
        files.count == other.files.count && zip(files, other.files).allSatisfy { $0 === $1 }
    }

    func hasSameText(as other: DiffText) -> Bool {
        main.document.text == other.main.document.text && sides?.old.document.text == other.sides?.old.document.text && sides?.new.document.text == other.sides?.new.document.text
    }

    // MARK: Looking up lines

    func file(atLine line: Int) -> Int? { Ascending.last(starts.count) { starts[$0] <= line } }

    /// The first line below a file's header.
    func contentStart(ofFile file: Int) -> Int { starts[file] + (file > 0 ? 2 : 0) }

    /// Where a file opens: at its first change when it shows whole, else right below its header.
    func openingLine(ofFile file: Int) -> Int {
        let start = contentStart(ofFile: file)
        guard case .wholeFile = files[file].content, let first = hunks.first(where: { $0.file == file }), first.line != main.blocks.first(where: { $0.file == file })?.lines.lowerBound else { return start }
        return first.line
    }

    /// The file whose header is above the text when `line` is the first one in view.
    func pinnedFile(atLine line: Int) -> Int? {
        file(atLine: line).map { line < contentStart(ofFile: $0) ? $0 - 1 : $0 }
    }

    /// The lines of a file, with the room for its header.
    func lines(ofFile file: Int) -> Range<Int> { starts[file]..<(file + 1 < starts.count ? starts[file + 1] : main.lineCount) }

    /// The hunk at `line`: the last one that starts at or above it, or the first one of its file above that file's hunks.
    func hunk(atLine line: Int) -> Int? {
        guard !hunks.isEmpty else { return nil }
        guard let above = Ascending.last(hunks.count, where: { hunks[$0].line <= line }) else { return 0 }
        return hunks[above].file == file(atLine: line) ? above : min(above + 1, hunks.count - 1)
    }

    /// The lines of a hunk from its header to the next hunk or the end of its file.
    func lines(ofHunk hunk: Int) -> Range<Int> {
        let end = lines(ofFile: hunks[hunk].file).upperBound
        return hunks[hunk].line..<(hunks.indices.contains(hunk + 1) ? min(hunks[hunk + 1].line, end) : end)
    }

    /// The line with a number in `file` and the side it stands on, the new version first.
    func line(numbered number: Int, inFile file: Int) -> (side: DiffColumn.Side?, line: Int)? {
        let columns = [main, sides?.new, sides?.old].compactMap { $0 }
        for numberOf in [\DiffLine.newNumber, \.oldNumber] {
            for column in columns {
                if let line = column.firstLine(ofFile: file, where: { $0[keyPath: numberOf] == number }) { return (column.side, line) }
            }
        }
        return nil
    }

    /// The index of the first spacer at or below `first`.
    func firstSpacer(from first: Int) -> Int { (Ascending.last(spacers.count) { spacers[$0].line < first } ?? -1) + 1 }

    // MARK: Looks

    /// Where the changed lines sit, by the places of the text's lines and those of both sides.
    func overview(_ positions: LinePositions, old: LinePositions?, new: LinePositions?) -> OverviewMarks {
        var marks = OverviewMarks()
        for file in files.indices where !files[file].showsBlame {
            guard let diff = files[file].diff else { continue }
            if diff.isNew || diff.isDeleted {
                guard main.blocks(ofFile: file).first != nil else { continue }
                // One mark over everything: beside its lines alone, the headers above them would look like an unchanged start.
                let lines = lines(ofFile: file)
                let top = positions.y(ofLine: lines.lowerBound + (file > 0 ? 1 : 0))
                marks.add(diff.isNew ? .added : .removed, minY: top, height: positions.y(ofLine: lines.upperBound) - top)
                continue
            }
            for block in main.blocks(ofFile: file) { marks.add(main.lines(of: block), from: block.lines.lowerBound, of: positions) }
            guard let sides, let old, let new else { continue }
            for pair in sides.pairs(ofFile: file) {
                let top = positions.y(ofLine: sides.pairs[pair].room)
                let heights = sides.heights(ofPair: pair, old: old, new: new)
                for change in sides.changes(ofPair: pair, old: old, new: new) {
                    // Beside the longer side, which scrolls with the rest of the text; a replacement shows both colours, as its lines do in one text.
                    let start = top + (heights.old >= heights.new ? change.oldStart : change.newStart)
                    let height = max(change.old, change.new)
                    let removed = height * change.old / (change.old + change.new)
                    if removed > 0 { marks.add(.removed, minY: start, height: removed) }
                    if removed < height { marks.add(.added, minY: start + removed, height: height - removed) }
                }
            }
        }
        return marks
    }
}

/// Searches among places in ascending order.
enum Ascending {
    /// The last of `count` places for which `isBefore` holds.
    static func last(_ count: Int, where isBefore: (Int) -> Bool) -> Int? {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if isBefore(middle) { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? low - 1 : nil
    }
}

extension DiffLine.Kind {
    @MainActor var tint: NSColor? {
        switch self {
        case .added: Theme.moss
        case .removed: Theme.persimmon
        case .context: nil
        }
    }
}

@MainActor
extension TextViewerDecoration {
    /// The line and gutter wash of an added or removed line, nil for context.
    init?(_ kind: DiffLine.Kind) {
        guard let tint = kind.tint else { return nil }
        self.init(wash: tint.withAlphaComponent(Theme.Diff.lineTint), gutterWash: tint.withAlphaComponent(Theme.Diff.numberTint))
    }
}

/// The line numbers and the sign of each line, in the viewer's gutter: the old and the new number, or that of the one side the viewer shows.
@MainActor
final class DiffSideColumn: TextViewerSideColumn {
    /// With both numbers.
    static let fullWidth = 2 * Theme.Diff.numberColumn + Theme.Diff.signColumn
    var width: CGFloat { CGFloat(numbers.count) * Theme.Diff.numberColumn + Theme.Diff.signColumn }
    private let numbers: [KeyPath<DiffLine, Int?>]
    private let line: (Int) -> DiffLine?

    init(side: DiffColumn.Side? = nil, line: @escaping (Int) -> DiffLine?) {
        numbers = switch side {
        case .old: [\.oldNumber]
        case .new: [\.newNumber]
        case nil: [\.oldNumber, \.newNumber]
        }
        self.line = line
    }

    func draw(line index: Int, in rect: CGRect) {
        guard let line = line(index) else { return }
        let font = Theme.mono
        let top = rect.minY + (rect.height - ceil(font.ascender - font.descender + font.leading)) / 2
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.inkFaint]
        var columnEnd = rect.minX
        for number in numbers {
            columnEnd += Theme.Diff.numberColumn
            guard let value = line[keyPath: number] else { continue }
            let text = NSAttributedString(string: "\(value)", attributes: attributes)
            text.draw(at: CGPoint(x: columnEnd - Theme.Diff.textInset - text.size().width, y: top))
        }
        let sign = switch line.kind {
        case .added: "+"
        case .removed: "−"
        case .context: ""
        }
        let tint = line.kind.tint ?? Theme.inkMuted
        NSAttributedString(string: sign, attributes: [.font: font, .foregroundColor: tint]).draw(at: CGPoint(x: columnEnd + Theme.Diff.textInset / 2, y: top))
    }
}

/// A line's place on both sides of the comparison; nil on the side it does not exist.
struct NumberPair: Hashable {
    let old: Int?
    let new: Int?

    init(_ line: DiffLine) {
        old = line.oldNumber
        new = line.newNumber
    }

    /// The place of each of a file's lines; a pair of old and new number occurs once in it.
    static func places(of lines: [DiffLine]) -> [NumberPair: Int] {
        Dictionary(lines.enumerated().map { (NumberPair($1), $0) }, uniquingKeysWith: { first, _ in first })
    }
}

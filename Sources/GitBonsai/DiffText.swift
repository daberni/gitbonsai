import GitBonsaiCore
import AppKit
import GitEngine
import TextViewerModel

/// The files of a diff laid out as one text: which line of it is which line of a diff, and which only keeps room for a view, such as a file's or hunk's header.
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
    }

    struct Spacer {
        let line: Int
        fileprivate(set) var height: CGFloat
        let file: Int
        let part: Part
        /// Whether it is as tall as the view.
        let fillsView: Bool
    }

    /// Lines of one file that follow each other: a hunk with the lines shown around it, or the whole file.
    struct Block {
        let file: Int
        /// An index into `hunks`; nil for a whole file.
        let hunk: Int?
        let lines: Range<Int>
        /// No line of the file is hidden between this block and the one above, so a selection can go on across both.
        let joinsPrevious: Bool
    }

    /// A hunk of any of the files, in the order of the text.
    struct Hunk {
        let file: Int
        /// The hunk's index in its file's diff.
        let index: Int
        /// The line it starts with: that of its header, or its first one within a whole file.
        let line: Int
        /// Its block; nil within a whole file, where it has no header and cannot be staged.
        let block: Int?
    }

    let files: [DiffFile]
    private(set) var document = TextDocument(lines: [])
    private(set) var spacers: [Spacer] = []
    private(set) var blocks: [Block] = []
    private(set) var hunks: [Hunk] = []
    /// The first line of each file; from the second file on it keeps the space above the header.
    private(set) var starts: [Int] = []
    /// Whether the text shows a blame in place of the changes.
    let showsBlame: Bool
    /// The line of a diff behind each line of the text; nil for spacers.
    private var lines: [DiffLine?] = []

    /// `viewHeight` is the room below a file's pinned header.
    init(_ files: [DiffFile], viewHeight: CGFloat) {
        self.files = files
        showsBlame = files.contains(where: \.showsBlame)
        var texts: [String] = []
        func append(_ part: Part, _ height: CGFloat?, of file: Int) {
            spacers.append(Spacer(line: lines.count, height: height ?? viewHeight, file: file, part: part, fillsView: height == nil))
            lines.append(nil)
            texts.append(TextViewer.spacer)
        }
        func append(_ shown: [DiffLine], of file: Int, hunk: Int?, joinsPrevious: Bool = false) {
            blocks.append(Block(file: file, hunk: hunk, lines: lines.count..<(lines.count + shown.count), joinsPrevious: joinsPrevious))
            lines += shown.map { $0 }
            texts += shown.map(\.text)
        }
        for (index, file) in files.enumerated() {
            starts.append(lines.count)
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
                let first = lines.count
                append(file.wholeFileLines, of: index, hunk: nil)
                hunks += file.hunkStarts.map { Hunk(file: index, index: $0.hunk, line: first + $0.line, block: nil) }
            case .hunks:
                file.notices.forEach { append(.notice($0), Theme.Diff.noticeHeight, of: index) }
                let hidden = file.gaps.hidden
                for hunk in file.diff?.hunks.indices ?? 0..<0 {
                    hunks.append(Hunk(file: index, index: hunk, line: lines.count, block: blocks.count))
                    append(.hunk(hunks.count - 1), Theme.Diff.hunkHeight, of: index)
                    // Each hunk grows up from a row between its header and first line, and down from a row after its last line.
                    if hidden.indices.contains(hunk), hidden[hunk] != 0 { append(.gap(hunk, .up), Theme.Diff.gapHeight, of: index) }
                    append(file.shownLines(ofHunk: hunk), of: index, hunk: hunks.count - 1, joinsPrevious: hunk > 0 && hidden.indices.contains(hunk) && hidden[hunk] == 0)
                    if hidden.indices.contains(hunk + 1), hidden[hunk + 1] != 0 { append(.gap(hunk + 1, .down), Theme.Diff.gapHeight, of: index) }
                }
            }
        }
        document = TextDocument(lines: texts)
    }

    /// Follows a new height of the view; false when nothing depends on it.
    mutating func fit(viewHeight: CGFloat) -> Bool {
        let filling = spacers.indices.filter { spacers[$0].fillsView && spacers[$0].height != viewHeight }
        for index in filling { spacers[index].height = viewHeight }
        return !filling.isEmpty
    }

    /// The only file shown has no lines; its images or message fill the view.
    var isPlaceholder: Bool {
        guard files.count == 1, case .placeholder? = spacers.first?.part else { return false }
        return true
    }

    /// Whether the text and the room in it are the same, so a view that shows `other` can stay as it is.
    func hasSameLines(as other: DiffText) -> Bool {
        let hasSameFiles = files.count == other.files.count && zip(files, other.files).allSatisfy { $0 === $1 }
        let hasSameSpacers = spacers.count == other.spacers.count && zip(spacers, other.spacers).allSatisfy { $0.line == $1.line && $0.height == $1.height }
        return showsBlame == other.showsBlame && hasSameFiles && hasSameSpacers && document.text == other.document.text
    }

    // MARK: Looking up lines

    func line(_ line: Int) -> DiffLine? { lines.indices.contains(line) ? lines[line] : nil }

    func lines(of block: Block) -> [DiffLine] { lines[block.lines].compactMap { $0 } }

    func file(atLine line: Int) -> Int? { Self.last(starts.count) { starts[$0] <= line } }

    /// The first line below a file's header.
    func contentStart(ofFile file: Int) -> Int { starts[file] + (file > 0 ? 2 : 0) }

    /// Where a file opens: at its first change when it shows whole, else right below its header.
    func openingLine(ofFile file: Int) -> Int {
        let start = contentStart(ofFile: file)
        guard case .wholeFile = files[file].content, let first = hunks.first(where: { $0.file == file }), first.line != blocks.first(where: { $0.file == file })?.lines.lowerBound else { return start }
        return first.line
    }

    /// The file whose header is above the text when `line` is the first one in view.
    func pinnedFile(atLine line: Int) -> Int? {
        file(atLine: line).map { line < contentStart(ofFile: $0) ? $0 - 1 : $0 }
    }

    /// The lines of a file, with the room for its header.
    func lines(ofFile file: Int) -> Range<Int> { starts[file]..<(file + 1 < starts.count ? starts[file + 1] : lines.count) }

    func block(atLine line: Int) -> Block? {
        Self.last(blocks.count) { blocks[$0].lines.lowerBound <= line }.map { blocks[$0] }.flatMap { $0.lines.contains(line) ? $0 : nil }
    }

    /// The lines a selection started at `line` stays in: those of its block, or of the next one, and of the blocks around it with no hidden lines between.
    func selectableLines(from line: Int) -> Range<Int>? {
        guard var first = blocks.firstIndex(where: { $0.lines.upperBound > line }) ?? blocks.indices.last else { return nil }
        var last = first
        while blocks[first].joinsPrevious { first -= 1 }
        while last + 1 < blocks.count, blocks[last + 1].joinsPrevious { last += 1 }
        return blocks[first].lines.lowerBound..<blocks[last].lines.upperBound
    }

    /// The hunk at `line`: the last one that starts at or above it, or the first one of its file above that file's hunks.
    func hunk(atLine line: Int) -> Int? {
        guard !hunks.isEmpty else { return nil }
        guard let above = Self.last(hunks.count, where: { hunks[$0].line <= line }) else { return 0 }
        return hunks[above].file == file(atLine: line) ? above : min(above + 1, hunks.count - 1)
    }

    /// The lines of a hunk from its header to the next hunk or the end of its file.
    func lines(ofHunk hunk: Int) -> Range<Int> {
        let end = lines(ofFile: hunks[hunk].file).upperBound
        return hunks[hunk].line..<(hunks.indices.contains(hunk + 1) ? min(hunks[hunk + 1].line, end) : end)
    }

    /// The line with a number in `file`, by its new side first.
    func line(numbered number: Int, inFile file: Int) -> Int? {
        let range = lines(ofFile: file)
        return range.first { lines[$0]?.newNumber == number } ?? range.first { lines[$0]?.oldNumber == number }
    }

    /// The index of the first spacer at or below `first`.
    func firstSpacer(from first: Int) -> Int { (Self.last(spacers.count) { spacers[$0].line < first } ?? -1) + 1 }

    /// The last of `count` ascending places for which `isBefore` holds.
    private static func last(_ count: Int, where isBefore: (Int) -> Bool) -> Int? {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if isBefore(middle) { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? low - 1 : nil
    }

    // MARK: Looks

    /// Washes in the colour of the line’s side, the changed part of a paired line marked; the room around headers takes their ground. Nil for a line without a look of its own.
    func decoration(ofLine index: Int) -> TextViewerDecoration? {
        guard let line = line(index) else {
            var decoration = TextViewerDecoration()
            decoration.wash = Theme.surface1
            decoration.gutterWash = Theme.surface1
            return decoration
        }
        guard let block = block(atLine: index), !files[block.file].showsBlame else { return nil }
        let file = files[block.file]
        let place = index - block.lines.lowerBound
        let change: IntralineChange? = if let hunk = block.hunk.map({ hunks[$0].index }) {
            file.style.change(ofHunk: hunk, line: place - file.gaps.leadingCount(ofHunk: hunk))
        } else {
            file.style.change(ofFileLine: place)
        }
        var decoration = TextViewerDecoration(line.kind) ?? TextViewerDecoration()
        let showsInvisibles = file.style.options.showsInvisibles
        decoration.showsInvisibles = showsInvisibles && line.kind != .context
        decoration.carriageReturn = showsInvisibles && line.carriageReturn && file.style.notice == nil
        decoration.missingNewline = line.missingNewline
        if line.kind == .context, !decoration.carriageReturn, !decoration.missingNewline { return nil }
        if let tint = line.kind.tint, let scalars = change?.range {
            decoration.marks = [TextViewerDecoration.Mark(columns: Self.utf16Columns(of: scalars, in: line.text), tint: tint.withAlphaComponent(Theme.Diff.emphasisTint))]
        }
        return decoration
    }

    /// Syntax colours of a line, once its file's are known.
    func colours(ofLine index: Int) -> [(line: Int, columns: Range<Int>, color: NSColor)] {
        guard let line = line(index), let file = file(atLine: index), let syntax = files[file].style.syntax else { return [] }
        return syntax.styles(of: line).compactMap { styled in
            DiffSyntax.token(ofStyle: styled.style).map { (index, Self.utf16Columns(of: styled.range, in: line.text), Theme.Syntax.color($0)) }
        }
    }

    /// Where the changed lines sit, by the places of the text's lines.
    func overview(_ positions: LinePositions) -> OverviewMarks {
        var marks = OverviewMarks()
        for block in blocks where !files[block.file].showsBlame {
            guard let diff = files[block.file].diff else { continue }
            if diff.isNew || diff.isDeleted {
                // One mark over everything: beside its lines alone, the headers above them would look like an unchanged start.
                let lines = lines(ofFile: block.file)
                let top = positions.y(ofLine: lines.lowerBound + (block.file > 0 ? 1 : 0))
                marks.add(diff.isNew ? .added : .removed, minY: top, height: positions.y(ofLine: lines.upperBound) - top)
            } else {
                marks.add(self.lines(of: block), from: block.lines.lowerBound, of: positions, at: 0)
            }
        }
        return marks
    }

    /// The intraline diff counts Unicode scalars; the viewer counts UTF-16 units.
    private static func utf16Columns(of scalars: Range<Int>, in text: String) -> Range<Int> {
        let view = text.unicodeScalars
        let lower = view.index(view.startIndex, offsetBy: min(scalars.lowerBound, view.count))
        let upper = view.index(view.startIndex, offsetBy: min(scalars.upperBound, view.count))
        let start = text.utf16.distance(from: text.utf16.startIndex, to: lower)
        return start..<(start + text.utf16.distance(from: lower, to: upper))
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

/// The old and new line number and the sign of each line, in the viewer's gutter.
@MainActor
final class DiffSideColumn: TextViewerSideColumn {
    static var width: CGFloat { 2 * Theme.Diff.numberColumn + Theme.Diff.signColumn }
    var width: CGFloat { Self.width }
    private let line: (Int) -> DiffLine?

    init(line: @escaping (Int) -> DiffLine?) {
        self.line = line
    }

    func draw(line index: Int, in rect: CGRect) {
        guard let line = line(index) else { return }
        let font = Theme.mono
        let top = rect.minY + (rect.height - ceil(font.ascender - font.descender + font.leading)) / 2
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.inkFaint]
        func number(_ value: Int?, columnEnd: CGFloat) {
            guard let value else { return }
            let text = NSAttributedString(string: "\(value)", attributes: attributes)
            text.draw(at: CGPoint(x: rect.minX + columnEnd - Theme.Diff.textInset - text.size().width, y: top))
        }
        number(line.oldNumber, columnEnd: Theme.Diff.numberColumn)
        number(line.newNumber, columnEnd: 2 * Theme.Diff.numberColumn)
        let sign = switch line.kind {
        case .added: "+"
        case .removed: "−"
        case .context: ""
        }
        let tint = line.kind.tint ?? Theme.inkMuted
        NSAttributedString(string: sign, attributes: [.font: font, .foregroundColor: tint]).draw(at: CGPoint(x: rect.minX + 2 * Theme.Diff.numberColumn + Theme.Diff.textInset / 2, y: top))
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
}

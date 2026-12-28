import GitBonsaiCore
import AppKit
import GitEngine
import TextViewerModel

/// The lines one text viewer of a diff shows, and how they look: the text across the whole width, or one of the two sides beside each other.
@MainActor
struct DiffColumn {
    enum Side {
        case old
        case new

        fileprivate var hidden: DiffLine.Kind { self == .old ? .added : .removed }
    }

    /// Lines of one file that follow each other: a hunk with the lines shown around it, or the whole file.
    struct Block {
        let file: Int
        /// An index into the hunks of the `DiffText`; nil for a whole file.
        let hunk: Int?
        /// The hunk's index in its file's diff.
        fileprivate let hunkInFile: Int?
        let lines: Range<Int>
        /// No line of the file is hidden between this block and the one above, so a selection can go on across both.
        let joinsPrevious: Bool
        /// Which of the hunk's shown lines each line is, ascending; nil where the block has all of them.
        fileprivate let places: [Int]?

        /// The place of a line of the text among the hunk's shown lines.
        func place(ofLine line: Int) -> Int {
            let index = line - lines.lowerBound
            return places?[index] ?? index
        }

        /// The line of the text at a place among the hunk's shown lines; nil where this side leaves it out.
        func line(atPlace place: Int) -> Int? {
            guard let places else { return lines.lowerBound + place }
            return Ascending.last(places.count) { places[$0] <= place }.flatMap { places[$0] == place ? lines.lowerBound + $0 : nil }
        }
    }

    let files: [DiffFile]
    /// Nil for the text across the whole width.
    let side: Side?
    let document: TextDocument
    let blocks: [Block]
    /// The line of a diff behind each line of the text; nil for spacers.
    private let lines: [DiffLine?]
    /// Where the other side has lines this one lacks: the colour of the hairline above a line, or below it at the end of a block; a block without lines has it below its spacer.
    private let rulesAbove: [Int: NSColor]
    private let rulesBelow: [Int: NSColor]

    var lineCount: Int { lines.count }

    // MARK: Looking up lines

    func line(_ line: Int) -> DiffLine? { lines.indices.contains(line) ? lines[line] : nil }

    func lines(of block: Block) -> [DiffLine] { lines[block.lines].compactMap { $0 } }

    func block(atLine line: Int) -> Block? {
        Ascending.last(blocks.count) { blocks[$0].lines.lowerBound <= line }.map { blocks[$0] }.flatMap { $0.lines.contains(line) ? $0 : nil }
    }

    func blocks(ofFile file: Int) -> ArraySlice<Block> {
        let end = Ascending.last(blocks.count) { blocks[$0].file <= file }.map { $0 + 1 } ?? 0
        let start = Ascending.last(blocks.count) { blocks[$0].file < file }.map { $0 + 1 } ?? 0
        return blocks[start..<end]
    }

    func firstLine(ofFile file: Int, where matches: (DiffLine) -> Bool) -> Int? {
        for block in blocks(ofFile: file) {
            if let line = block.lines.first(where: { lines[$0].map(matches) == true }) { return line }
        }
        return nil
    }

    /// The lines a selection started at `line` stays in: those of its block, or of the next one, and of the blocks around it with no hidden lines between.
    func selectableLines(from line: Int) -> Range<Int>? {
        guard var first = blocks.firstIndex(where: { $0.lines.upperBound > line }) ?? blocks.indices.last else { return nil }
        var last = first
        while blocks[first].joinsPrevious { first -= 1 }
        while last + 1 < blocks.count, blocks[last + 1].joinsPrevious { last += 1 }
        return blocks[first].lines.lowerBound..<blocks[last].lines.upperBound
    }

    /// Lines of the text by hunk, as places among each hunk's shown lines; a whole file has no hunk to act on.
    func byHunk(_ lines: IndexSet) -> [Int: IndexSet] {
        var result: [Int: IndexSet] = [:]
        for line in lines {
            guard let block = block(atLine: line), let hunk = block.hunk else { continue }
            result[hunk, default: []].insert(block.place(ofLine: line))
        }
        return result
    }

    // MARK: Looks

    /// Washes in the colour of the line’s side, the changed part of a paired line marked; the room around headers takes their ground, that beside a longer side stays plain. Nil for a line without a look of its own.
    func decoration(ofLine index: Int) -> TextViewerDecoration? {
        guard let line = line(index) else {
            var decoration = TextViewerDecoration()
            decoration.ruleBelow = rulesBelow[index]
            guard side == nil else { return decoration }
            decoration.wash = Theme.surface1
            decoration.gutterWash = Theme.surface1
            return decoration
        }
        guard let block = block(atLine: index), !files[block.file].showsBlame else { return nil }
        let file = files[block.file]
        let place = block.place(ofLine: index)
        let change: IntralineChange? = if let hunk = block.hunkInFile {
            file.style.change(ofHunk: hunk, line: place - file.gaps.leadingCount(ofHunk: hunk))
        } else {
            file.style.change(ofFileLine: place)
        }
        var decoration = TextViewerDecoration(line.kind) ?? TextViewerDecoration()
        let showsInvisibles = file.style.options.showsInvisibles
        decoration.showsInvisibles = showsInvisibles && line.kind != .context
        decoration.carriageReturn = showsInvisibles && line.carriageReturn && file.style.notice == nil
        decoration.missingNewline = line.missingNewline
        decoration.ruleAbove = rulesAbove[index]
        decoration.ruleBelow = rulesBelow[index]
        let hasRule = decoration.ruleAbove != nil || decoration.ruleBelow != nil
        if line.kind == .context, !decoration.carriageReturn, !decoration.missingNewline, !hasRule { return nil }
        if let tint = line.kind.tint, let scalars = change?.range {
            decoration.marks = [TextViewerDecoration.Mark(columns: Self.utf16Columns(of: scalars, in: line.text), tint: tint.withAlphaComponent(Theme.Diff.emphasisTint))]
        }
        return decoration
    }

    /// Syntax colours of a line, once its file's are known.
    func colours(ofLine index: Int) -> [(line: Int, columns: Range<Int>, color: NSColor)] {
        guard let line = line(index), let file = block(atLine: index)?.file, let syntax = files[file].style.syntax else { return [] }
        return syntax.styles(of: line).compactMap { styled in
            DiffSyntax.token(ofStyle: styled.style).map { (index, Self.utf16Columns(of: styled.range, in: line.text), Theme.Syntax.color($0)) }
        }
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

extension DiffColumn {
    /// Collects the lines of a column from top to bottom.
    @MainActor
    struct Builder {
        private let files: [DiffFile]
        private let side: Side?
        private var texts: [String] = []
        private var lines: [DiffLine?] = []
        private var blocks: [Block] = []
        private var rulesAbove: [Int: NSColor] = [:]
        private var rulesBelow: [Int: NSColor] = [:]

        init(files: [DiffFile], side: Side?) {
            self.files = files
            self.side = side
        }

        var lineCount: Int { lines.count }

        mutating func appendSpacer() {
            lines.append(nil)
            texts.append(TextViewer.spacer)
        }

        /// Appends those of the `shown` lines that exist on the column's side.
        mutating func append(_ shown: [DiffLine], of file: Int, hunk: DiffText.Hunk? = nil, at index: Int? = nil, joinsPrevious: Bool = false) {
            let places = side.map { side in shown.indices.filter { shown[$0].kind != side.hidden } }
            let own = places?.map { shown[$0] } ?? shown
            blocks.append(Block(file: file, hunk: index, hunkInFile: hunk?.index, lines: lines.count..<(lines.count + own.count), joinsPrevious: joinsPrevious, places: places))
            lines += own.map { $0 }
            texts += own.map(\.text)
        }

        /// Marks where the last block lacks lines the other side has.
        mutating func addRule(at line: Int, _ color: NSColor) {
            guard let block = blocks.last else { return }
            let rule = color.withAlphaComponent(Theme.Diff.bandEdge)
            if block.lines.contains(line) { rulesAbove[line] = rule } else { rulesBelow[line - 1] = rule }
        }

        func build() -> DiffColumn {
            return DiffColumn(files: files, side: side, document: TextDocument(lines: texts), blocks: blocks, lines: lines, rulesAbove: rulesAbove, rulesBelow: rulesBelow)
        }
    }
}

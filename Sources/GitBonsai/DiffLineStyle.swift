import GitBonsaiCore
import AppKit
import GitEngine

/// How the lines of one diff are drawn: the changed part of each paired line, a notice for a line ending conversion, and the options such as invisible characters.
@MainActor
struct DiffLineStyle {
    var options: DiffOptions
    /// The changed part of each paired line, by hunk and line index, or by line index of the whole file.
    private var hunkChanges: [[Int: IntralineChange]] = []
    private var fileChanges: [Int: IntralineChange] = [:]
    /// Set when every line only changed its ending; one notice replaces the markers on each line.
    private var lineEndingConversion: (from: LineEnding, to: LineEnding)?
    /// Syntax colours of the hunks' lines, once both versions of the file are parsed.
    var syntax: DiffSyntax?

    init(options: DiffOptions) {
        self.options = options
    }

    /// Pairs the lines of a newly read diff; linear in the length of the paired lines.
    mutating func prepare(diff: FileDiff?, fileLines: [DiffLine]) {
        hunkChanges = diff?.hunks.map { IntralineDiff.changes(in: $0.lines) } ?? []
        fileChanges = IntralineDiff.changes(in: fileLines)
        lineEndingConversion = diff?.lineEndingConversion
        syntax = nil
    }

    var notice: String? {
        lineEndingConversion.map { String(localized: "diff.lineEndings", defaultValue: "Line endings: \($0.from.rawValue) → \($0.to.rawValue)", bundle: .module, comment: "Notice above a diff in which every line only changed its line ending, e.g. Line endings: LF → CRLF") }
    }

    /// The changed part of a paired line of a hunk.
    func change(ofHunk hunk: Int, line: Int) -> IntralineChange? {
        hunkChanges.indices.contains(hunk) ? hunkChanges[hunk][line] : nil
    }

    /// The changed part of a line of the whole file, paired with its counterpart.
    func change(ofFileLine index: Int) -> IntralineChange? {
        fileChanges[index]
    }
}

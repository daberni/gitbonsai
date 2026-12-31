import Foundation

/// Lines added and removed in one file.
public struct DiffStat: Sendable, Hashable {
    public let added: Int
    public let removed: Int

    public init(added: Int, removed: Int) {
        self.added = added
        self.removed = removed
    }
}

public struct DiffLine: Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case context, added, removed }

    public let kind: Kind
    /// The line without its line ending; a CR before the LF is in `carriageReturn`, since AppKit would lay it out as a second line.
    public let text: String
    /// Line number in the old and the new version; nil on the side the line does not exist.
    public let oldNumber: Int?
    public let newNumber: Int?
    /// Followed by git's "\ No newline at end of file".
    public let missingNewline: Bool
    /// The line ended with CR LF.
    public let carriageReturn: Bool

    public init(kind: Kind, text: String, oldNumber: Int?, newNumber: Int?, missingNewline: Bool = false, carriageReturn: Bool = false) {
        self.kind = kind
        self.text = text
        self.oldNumber = oldNumber
        self.newNumber = newNumber
        self.missingNewline = missingNewline
        self.carriageReturn = carriageReturn
    }
}

public struct DiffHunk: Sendable, Hashable {
    public let oldStart: Int
    public let oldCount: Int
    public let newStart: Int
    public let newCount: Int
    /// The function or section git prints after the `@@` range, may be empty.
    public let section: String
    public let lines: [DiffLine]
    /// The `@@ … @@` line.
    public let header: String
    /// The hunk's bytes exactly as git printed them, header line included; patches are built from these.
    let rawPatch: Data

    public init(oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, section: String, lines: [DiffLine], header: String, rawPatch: Data) {
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.section = section
        self.lines = lines
        self.header = header
        self.rawPatch = rawPatch
    }
}

/// The unified diff of one file.
public struct FileDiff: Sendable, Hashable {
    /// Unchanged lines git shows around a change; a hunk ends with fewer only where the file ends.
    public static let contextLineCount = 3

    public let path: String
    /// Set when the file was renamed or copied.
    public let oldPath: String?
    /// The file was copied from `oldPath`, which still exists; otherwise a set `oldPath` means a rename.
    public let isCopy: Bool
    /// git's similarity score of a rename or copy, in percent.
    public let similarity: Int?
    public let isNew: Bool
    public let isDeleted: Bool
    public let isBinary: Bool
    /// Both set when the file mode changed, for instance `100644` and `100755`.
    public let oldMode: String?
    public let newMode: String?
    public let hunks: [DiffHunk]
    /// Read without whitespace changes: a line that changed only in whitespace is a context line with the text of the new side.
    public let ignoresWhitespace: Bool
    /// The bytes before the first hunk (`diff --git`, modes, `---`, `+++`), needed to apply a single hunk.
    let rawHeader: Data
    /// The old side's blob as the header's `index` line names it.
    var indexedOldBlob: Substring? {
        let index = String(decoding: rawHeader, as: UTF8.self).split(separator: "\n").first { $0.hasPrefix("index ") }
        return index?.dropFirst("index ".count).prefix { $0 != "." }
    }

    public init(path: String, oldPath: String?, isCopy: Bool = false, similarity: Int? = nil, isNew: Bool, isDeleted: Bool, isBinary: Bool, oldMode: String? = nil, newMode: String? = nil, hunks: [DiffHunk], ignoresWhitespace: Bool = false, rawHeader: Data) {
        self.path = path
        self.oldPath = oldPath
        self.isCopy = isCopy
        self.similarity = similarity
        self.isNew = isNew
        self.isDeleted = isDeleted
        self.isBinary = isBinary
        self.oldMode = oldMode
        self.newMode = newMode
        self.hunks = hunks
        self.ignoresWhitespace = ignoresWhitespace
        self.rawHeader = rawHeader
    }

    /// There is text to edit or blame; a deleted file has none left.
    public var hasText: Bool { !isBinary && !isDeleted }

    /// What happened to the file, in the terms of `--name-status`.
    public var change: FileState {
        if isNew { return .added }
        if isDeleted { return .deleted }
        if oldPath != nil { return isCopy ? .copied : .renamed }
        return .modified
    }

    /// The file modes when they differ.
    public var modeChange: (old: String, new: String)? {
        guard let oldMode, let newMode, oldMode != newMode else { return nil }
        return (oldMode, newMode)
    }

    public var stat: DiffStat {
        let lines = hunks.flatMap(\.lines)
        return DiffStat(added: lines.filter { $0.kind == .added }.count, removed: lines.filter { $0.kind == .removed }.count)
    }
}

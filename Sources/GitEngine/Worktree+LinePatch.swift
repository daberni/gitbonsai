import Foundation

extension Worktree {
    /// Stages, unstages or discards only the selected lines of `file`, given by hunk index and line index within the hunk, as shown from `source` (`.unstaged` or `.untracked` to stage or discard, `.staged` to unstage). Context lines in the selection are ignored; a selection without added or removed lines does nothing.
    /// The patch comes from a fresh read without textconv and with `--binary`, so it carries the file's own bytes; when its hunks differ from the shown ones, nothing is applied and `LinePatchMismatch` is thrown. Whitespace changes the diff left out stay where they are.
    public func apply(lines selection: [Int: IndexSet], of file: FileDiff, in source: DiffSource, _ direction: PatchDirection) async throws {
        guard var applicable = try await applicableDiff(of: file, in: source), applicable.hunks.count == file.hunks.count, zip(applicable.hunks, file.hunks).allSatisfy({ $0.header == $1.header && $0.lines == $1.lines }) else { throw LinePatchMismatch() }
        applicable = applicable.replacingHunks(with: try await matchingContext(of: applicable.hunks, in: applicable, to: direction))
        guard let patch = LinePatch.patch(of: applicable, selecting: selection, direction: direction) else { return }
        _ = try await runner.runWrite(direction.applyArguments, stdin: patch)
    }

    /// The diff of the shown file as `git apply` needs it: no textconv, binary changes as data.
    private func applicableDiff(of file: FileDiff, in source: DiffSource) async throws -> FileDiff? {
        var machineDiff = MachineDiff(.patch)
        machineDiff.binary = true
        machineDiff.ignoresWhitespace = file.ignoresWhitespace
        let options = machineDiff.arguments
        let paths = [file.oldPath, file.path].compactMap { $0 }
        let result: GitCommandResult
        switch source {
        case .unstaged:
            result = try await runner.runRefreshingIndex(["diff"] + options + ["--"] + paths)
        case .staged:
            result = try await runner.run(["diff", "--cached"] + options + ["--"] + paths)
        case .untracked:
            // Exits with 1 because the files differ.
            result = try await runner.run(["diff", "--no-index"] + options + ["--", "/dev/null", file.path], accepting: [0, 1])
        default:
            return nil
        }
        return DiffParser.parse(result.stdout, ignoringWhitespace: file.ignoresWhitespace).first
    }

    /// The hunks with the context lines of the side a patch applies to. Without whitespace changes git prints the new side's text for lines that differ only in whitespace, so staging needs the index's lines in their place and throws `LinePatchMismatch` when they differ in more than whitespace; in reverse the new side is what is there.
    func matchingContext(of hunks: [DiffHunk], in file: FileDiff, to direction: PatchDirection) async throws -> [DiffHunk] {
        guard file.ignoresWhitespace, direction == .stage, let location = blobSides(of: file, in: .unstaged).old else { return hunks }
        let old = try await blobData(at: location)
        var oldLines = old.split(separator: 0x0A, omittingEmptySubsequences: false)
        let endsWithNewline = oldLines.last?.isEmpty == true
        if endsWithNewline { oldLines.removeLast() }
        return try hunks.map { hunk in
            var patch = Data(hunk.header.utf8) + Data([0x0A])
            // git's "\ No newline" marker follows its line, so the raw lines are taken in step with the parsed ones.
            var raw = hunk.rawPatch.split(separator: 0x0A, omittingEmptySubsequences: false).dropFirst()
            for line in hunk.lines {
                guard let printed = raw.popFirst() else { throw LinePatchMismatch() }
                if raw.first?.first == UInt8(ascii: "\\") { raw.removeFirst() }
                var bytes = Data(printed)
                var missingNewline = line.missingNewline
                if line.kind == .context, let number = line.oldNumber {
                    // The replaced context always matches the index, so git can no longer notice that the index changed since the diff was read.
                    guard oldLines.indices.contains(number - 1), Self.withoutWhitespace(oldLines[number - 1]) == Self.withoutWhitespace(printed.dropFirst()) else { throw LinePatchMismatch() }
                    bytes = Data(" ".utf8) + oldLines[number - 1]
                    missingNewline = number == oldLines.count && !endsWithNewline
                }
                patch += bytes + Data([0x0A])
                if missingNewline { patch += Data("\\ No newline at end of file\n".utf8) }
            }
            return DiffHunk(oldStart: hunk.oldStart, oldCount: hunk.oldCount, newStart: hunk.newStart, newCount: hunk.newCount, section: hunk.section, lines: hunk.lines, header: hunk.header, rawPatch: patch)
        }
    }

    /// The bytes `git diff -w` compares.
    private static func withoutWhitespace(_ line: Data) -> Data {
        line.filter { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }
    }
}

private extension FileDiff {
    func replacingHunks(with hunks: [DiffHunk]) -> FileDiff {
        FileDiff(path: path, oldPath: oldPath, isCopy: isCopy, similarity: similarity, isNew: isNew, isDeleted: isDeleted, isBinary: isBinary, oldMode: oldMode, newMode: newMode, hunks: hunks, ignoresWhitespace: ignoresWhitespace, rawHeader: rawHeader)
    }
}

/// Where a hunk or a selection of lines goes with `git apply`.
public enum PatchDirection: Sendable {
    /// An unstaged or untracked diff, applied to the index.
    case stage
    /// A staged diff, applied to the index in reverse.
    case unstage
    /// An unstaged or untracked diff, applied to the working tree in reverse.
    case discard

    /// The patch is applied backwards: its new side is what is there now.
    fileprivate var isReverse: Bool { self != .stage }

    var applyArguments: [String] {
        switch self {
        case .stage: ["apply", "--cached", "--whitespace=nowarn", "-"]
        case .unstage: ["apply", "--cached", "--reverse", "--whitespace=nowarn", "-"]
        case .discard: ["apply", "--reverse", "--whitespace=nowarn", "-"]
        }
    }
}

/// Builds a patch that carries only some changed lines of a diff, from git's own bytes so that line endings and encodings stay as they are.
/// Applied forwards, an unselected removed line stays as context and an unselected added line is left out; applied in reverse the other way round, since there the new side is what exists.
private enum LinePatch {
    /// One line of a hunk as it goes into the patch.
    private struct Line {
        var kind: DiffLine.Kind
        /// The line's text bytes without the sign and the newline.
        var text: Data
        var missingNewline: Bool
    }

    /// The patch for the selected lines, by hunk index and line index within the hunk, or nil when the selection holds no added or removed line.
    static func patch(of file: FileDiff, selecting selection: [Int: IndexSet], direction: PatchDirection) -> Data? {
        var body = Data()
        var isComplete = true
        for (index, hunk) in file.hunks.enumerated() {
            let selected = selection[index] ?? IndexSet()
            let changed = IndexSet(hunk.lines.indices.filter { hunk.lines[$0].kind != .context })
            if !changed.isSubset(of: selected) { isComplete = false }
            guard !changed.intersection(selected).isEmpty, let part = patch(of: hunk, selecting: selected, reverse: direction.isReverse) else { continue }
            body.append(part)
        }
        guard !body.isEmpty else { return nil }
        return header(of: file, isComplete: isComplete, direction: direction) + body
    }

    /// A new or deleted file whose changes go only in part is a modification of the file that exists: only staging part of an untracked file still creates it. Taking part of a rename out again leaves the rename in place.
    private static func header(of file: FileDiff, isComplete: Bool, direction: PatchDirection) -> Data {
        let rewrites = file.isDeleted || (file.isNew && direction != .stage) || (file.oldPath != nil && direction.isReverse)
        guard !isComplete, rewrites else { return file.rawHeader }
        let lines = file.rawHeader.split(separator: 0x0A, omittingEmptySubsequences: false)
        let newPath = lines.first { $0.starts(with: Data("+++ b/".utf8)) || $0.starts(with: Data("+++ \"b/".utf8)) }
        let oldPath = lines.first { $0.starts(with: Data("--- a/".utf8)) || $0.starts(with: Data("--- \"a/".utf8)) }
        guard let path = newPath ?? oldPath else { return file.rawHeader }
        // The path after `--- ` or `+++ `, with git's a/ or b/ prefix, possibly quoted.
        let name = Data(path.dropFirst(4))
        let quoted = name.first == UInt8(ascii: "\"")
        let bare = Data(name.dropFirst(quoted ? 3 : 2))
        func side(_ prefix: String) -> Data { (quoted ? Data("\"".utf8) : Data()) + Data(prefix.utf8) + bare }
        var header = Data("diff --git ".utf8) + side("a/") + Data(" ".utf8) + side("b/") + Data([0x0A])
        header += Data("--- ".utf8) + side("a/") + Data([0x0A])
        header += Data("+++ ".utf8) + side("b/") + Data([0x0A])
        return header
    }

    private static func patch(of hunk: DiffHunk, selecting selected: IndexSet, reverse: Bool) -> Data? {
        var lines: [Line] = []
        // A run of changed lines keeps the order of the side the patch applies to; a kept pair of a removed and an added line stays together, so the replacement takes the removed line's place.
        // Forwards, the removed side is fixed and the added lines follow the last selected removed one; in reverse the added side is fixed and the removed lines go before the first selected added one.
        var fixed: [Line] = [], moving: [Line] = []
        func flush() {
            let selectedKind: DiffLine.Kind = reverse ? .added : .removed
            if reverse {
                let split = fixed.firstIndex { $0.kind == selectedKind } ?? 0
                lines += fixed[..<split] + moving + fixed[split...]
            } else {
                // A last line without newline stays last on the old side, so lines added after it follow it.
                let split = fixed.lastIndex { $0.kind == selectedKind }.map { $0 + 1 } ?? (fixed.last?.missingNewline == true ? fixed.count : 0)
                lines += fixed[..<split] + moving + fixed[split...]
            }
            fixed = []
            moving = []
        }
        for (index, line) in parsedLines(of: hunk).enumerated() {
            guard line.kind != .context else {
                flush()
                lines.append(line)
                continue
            }
            let onFixedSide = (line.kind == .removed) != reverse
            if selected.contains(index) {
                if onFixedSide { fixed.append(line) } else { moving.append(line) }
            } else if onFixedSide {
                // The line exists on the side the patch applies to, so it stays as it is.
                fixed.append(Line(kind: .context, text: line.text, missingNewline: line.missingNewline))
            }
        }
        flush()
        lines = keepingNewlines(lines)
        guard lines.contains(where: { $0.kind != .context }) else { return nil }
        let oldCount = lines.filter { $0.kind != .added }.count
        let newCount = lines.filter { $0.kind != .removed }.count
        // An empty side names the line before it; a side that becomes empty or not moves by one.
        let oldStart = hunk.oldStart + (hunk.oldCount == 0 && oldCount > 0 ? 1 : hunk.oldCount > 0 && oldCount == 0 ? -1 : 0)
        let newStart = hunk.newStart + (hunk.newCount == 0 && newCount > 0 ? 1 : hunk.newCount > 0 && newCount == 0 ? -1 : 0)
        var data = Data("@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@\n".utf8)
        for line in lines {
            let sign: String = switch line.kind {
            case .added: "+"
            case .removed: "-"
            case .context: " "
            }
            data += Data(sign.utf8) + line.text + Data([0x0A])
            if line.missingNewline { data += Data("\\ No newline at end of file\n".utf8) }
        }
        return data
    }

    /// The hunk's lines from git's bytes, with git's "\\ No newline at end of file" folded into the line before it.
    private static func parsedLines(of hunk: DiffHunk) -> [Line] {
        var raw = hunk.rawPatch.split(separator: 0x0A, omittingEmptySubsequences: false)
        if raw.last?.isEmpty == true { raw.removeLast() }
        var lines: [Line] = []
        for bytes in raw.dropFirst() {
            if bytes.first == UInt8(ascii: "\\") {
                if !lines.isEmpty { lines[lines.count - 1].missingNewline = true }
                continue
            }
            let kind: DiffLine.Kind = switch bytes.first {
            case UInt8(ascii: "+"): .added
            case UInt8(ascii: "-"): .removed
            default: .context
            }
            lines.append(Line(kind: kind, text: Data(bytes.dropFirst()), missingNewline: false))
        }
        return lines
    }

    /// A line without a newline that became context cannot be followed by more lines of the new side; it is replaced by itself with a newline, which is what the kept lines after it imply.
    private static func keepingNewlines(_ lines: [Line]) -> [Line] {
        var result: [Line] = []
        for (index, line) in lines.enumerated() {
            let followed = lines[(index + 1)...].contains { $0.kind != .removed }
            guard line.kind == .context, line.missingNewline, followed else {
                result.append(line)
                continue
            }
            result.append(Line(kind: .removed, text: line.text, missingNewline: true))
            result.append(Line(kind: .added, text: line.text, missingNewline: false))
        }
        return result
    }
}

/// The file's diff changed between showing it and acting on the selected lines, or textconv made what was shown differ from the file's bytes.
public struct LinePatchMismatch: Error, LocalizedError {
    public var errorDescription: String? { "The diff no longer matches the file; read it again and select the lines anew." }
}

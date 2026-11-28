import Foundation

extension Worktree {
    /// Stages, unstages or discards only the selected lines of `file`, given by hunk index and line index within the hunk, as shown from `source` (`.unstaged` or `.untracked` to stage or discard, `.staged` to unstage). Context lines in the selection are ignored; a selection without added or removed lines does nothing.
    /// The patch comes from a fresh read without textconv and with `--binary`, so it carries the file's own bytes; when its hunks differ from the shown ones, nothing is applied and `LinePatchMismatch` is thrown.
    public func apply(lines selection: [Int: IndexSet], of file: FileDiff, in source: DiffSource, _ direction: LinePatchDirection) async throws {
        guard let applicable = try await applicableDiff(of: file, in: source), applicable.hunks.count == file.hunks.count, zip(applicable.hunks, file.hunks).allSatisfy({ $0.header == $1.header && $0.lines == $1.lines }) else { throw LinePatchMismatch() }
        guard let patch = LinePatch.patch(of: applicable, selecting: selection, direction: direction) else { return }
        let arguments: [String] = switch direction {
        case .stage: ["apply", "--cached", "--whitespace=nowarn", "-"]
        case .unstage: ["apply", "--cached", "--reverse", "--whitespace=nowarn", "-"]
        case .discard: ["apply", "--reverse", "--whitespace=nowarn", "-"]
        }
        _ = try await runner.runWrite(arguments, stdin: patch)
    }

    /// The diff of the shown file as `git apply` needs it: no textconv, binary changes as data.
    private func applicableDiff(of file: FileDiff, in source: DiffSource) async throws -> FileDiff? {
        var machineDiff = MachineDiff(.patch)
        machineDiff.binary = true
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
        return DiffParser.parse(result.stdout).first
    }
}

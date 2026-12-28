import Foundation

/// The options of every `git diff`, `diff-tree` and `log -p` whose output the engine parses, hashes or applies.
/// Every one is spelled out, so that no diff setting of the user (`diff.noprefix`, `diff.mnemonicPrefix`, `diff.relative`, `diff.external`, `diff.algorithm`, `diff.context`, `diff.renames`, `diff.submodule`, `color.diff`) reaches the output.
/// New diff reads build their arguments here instead of listing options themselves.
struct MachineDiff: Sendable {
    enum Output: Sendable {
        /// A patch with `a/` and `b/` prefixes, as the parser and `git apply -p1` expect.
        case patch
        /// `--numstat`; NUL-separated with `nulTerminated`.
        case numstat
        /// `--name-status`; NUL-separated with `nulTerminated`.
        case nameStatus
    }

    var output: Output
    /// `-M`, as git's own diff does by default; `--no-renames` otherwise.
    var detectsRenames = true
    /// Textconv drivers turn content into text for reading; patches that are hashed or applied must leave them out.
    var textconv = false
    /// `--binary`: binary changes as data `git apply` can write back.
    var binary = false
    /// `--text`: every file compared as text.
    var forcesText = false
    var nulTerminated = false
    /// Lines of context around each change; git's default of 3 unless set.
    var context = Int32(FileDiff.contextLineCount)
    var algorithm: Algorithm = .myers
    /// `-w`: lines that differ only in whitespace read as unchanged, with the text of the new side. A changed line ending counts as whitespace too.
    var ignoresWhitespace = false

    enum Algorithm: String, Sendable {
        case myers
        case histogram
    }

    init(_ output: Output) {
        self.output = output
    }

    /// The `a/` and `b/` prefixes the parser and `git apply -p1` expect, whatever `diff.noprefix` or `diff.mnemonicPrefix` configure.
    static let patchPrefixes = ["--src-prefix=a/", "--dst-prefix=b/"]

    var arguments: [String] {
        var args: [String] = switch output {
        case .patch: ["-p"] + Self.patchPrefixes + ["--unified=\(context)"]
        case .numstat: ["--numstat"]
        case .nameStatus: ["--name-status"]
        }
        args += ["--no-color", "--no-ext-diff", "--no-relative", "--submodule=short", "--diff-algorithm=\(algorithm.rawValue)"]
        args.append(detectsRenames ? "-M" : "--no-renames")
        if !textconv { args.append("--no-textconv") }
        if binary { args.append("--binary") }
        if forcesText { args.append("--text") }
        if nulTerminated { args.append("-z") }
        if ignoresWhitespace { args += ["-w", "--ignore-cr-at-eol"] }
        return args
    }

    /// For `git log -p` and `git show` whose output goes to `git patch-id`: the full commit ID heads each patch, whatever `format.pretty`, `log.abbrevCommit` or `log.decorate` configure.
    static let patchLogHeader = ["--pretty=medium", "--no-abbrev-commit", "--no-decorate"]
}

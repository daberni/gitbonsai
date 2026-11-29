import Foundation

/// Where git runs: the repository in its common directory, or one worktree in its folder. Revisions resolve where git runs, so `HEAD` is a worktree's own; in the repository it names no worktree's checkout.
protocol GitScope: Sendable {
    var runner: GitRunner { get }
}

extension Repository: GitScope {}

extension Repository {
    /// The object name of the commit `revision` names, peeled through tags; throws git's error when it names none. A revision a user typed that starts with a dash is never read as an option.
    public func commit(of revision: Revision) async throws -> ObjectName { try await peeledCommit(revision) }
    /// The best common ancestor of two commits, or nil when they share none.
    public func mergeBase(_ first: Revision, _ second: Revision) async -> ObjectName? { await mergeBaseOf(first, second) }
    /// The number of commits in `base..tip`, which a rebase from `base` moves.
    public func commitCount(from base: Revision, to tip: Revision) async throws -> Int { try await countCommits(from: base, to: tip) }

    /// The commit `revision` names with its message and authorship, as `git log -1` reads it; nil when it names none.
    public func readCommit(_ revision: Revision) async -> Commit? {
        guard let id = try? await commit(of: revision), let result = try? await runner.run(["log", "-1", LogFormat.formatArgument, id.rawValue]) else { return nil }
        return LogParser.parse(result.stdout).first
    }
}

/// Reading single values: the commit a revision names and a config value.
extension GitScope {
    /// The object name of the commit `revision` names, peeled through tags: `git rev-parse --verify <revision>^{commit}`. Throws git's error when it names none.
    /// `--end-of-options` and the refusal of a leading dash keep a revision a user typed from being read as an option.
    func peeledCommit(_ revision: Revision) async throws -> ObjectName {
        let arguments = ["rev-parse", "--verify", "--end-of-options", "\(revision)^{commit}"]
        guard !revision.rawValue.isEmpty, !revision.rawValue.hasPrefix("-") else { throw GitError(arguments: arguments, exitCode: 128, stderr: "fatal: not a revision: \(revision)") }
        return ObjectName(try await runner.run(arguments).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The commit `revision` names, nil when it names none; any other failure, cancellation among them, is thrown.
    func existingCommit(_ revision: Revision) async throws -> ObjectName? {
        guard !revision.rawValue.isEmpty, !revision.rawValue.hasPrefix("-") else { return nil }
        let result = try await runner.run(["rev-parse", "--verify", "--quiet", "--end-of-options", "\(revision)^{commit}"], accepting: [0, 1])
        let sha = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.exitCode == 0 && !sha.isEmpty ? ObjectName(sha) : nil
    }

    /// Whether `ancestor` is `descendant` or one of its ancestors. git answers "no" with exit 1; anything else, an unknown revision or a cancelled run, is thrown rather than read as "no".
    func isAncestor(_ ancestor: Revision, of descendant: Revision) async throws -> Bool {
        try await runner.run(["merge-base", "--is-ancestor", ancestor.rawValue, descendant.rawValue], accepting: [0, 1]).exitCode == 0
    }

    /// The value git uses for `key`, nil when it is unset or empty; `type` lets git normalize it, such as `bool`.
    func configValue(_ key: String, type: String? = nil) async -> String? {
        let arguments = ["config"] + (type.map { ["--type=\($0)"] } ?? []) + ["--get", key]
        guard let result = try? await runner.run(arguments, accepting: [0, 1]) else { return nil }
        let value = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// The best common ancestor of two commits, or nil when they share none.
    func mergeBaseOf(_ first: Revision, _ second: Revision) async -> ObjectName? {
        guard let result = try? await runner.run(["merge-base", first.rawValue, second.rawValue]) else { return nil }
        let sha = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return sha.isEmpty ? nil : ObjectName(sha)
    }

    /// The number of commits in `base..tip`, which a rebase from `base` moves.
    func countCommits(from base: Revision, to tip: Revision) async throws -> Int {
        let result = try await runner.run(["rev-list", "--count", "\(base)..\(tip)"])
        return try Self.count(in: result)
    }

    /// The number `git rev-list --count` printed; output that is no number is git's error, not zero commits.
    static func count(in result: GitCommandResult) throws -> Int {
        let text = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let count = Int(text) else { throw GitError(arguments: result.arguments, exitCode: result.exitCode, stderr: "unexpected output: \(text)") }
        return count
    }

    /// The tree of a root commit's missing parent, in the repository's hash format.
    func emptyTree() async throws -> ObjectName {
        ObjectName(try await runner.run(["hash-object", "-t", "tree", "/dev/null"]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

extension GitScope {
    /// Whether `revision` names an object. `HEAD` names none in a repository without commits.
    func revisionExists(_ revision: String) async -> Bool {
        (try? await runner.run(["rev-parse", "--verify", "--quiet", revision])) != nil
    }
}

extension Repository {
    /// The commit `revision` names, such as a pasted SHA, or nil when it names none.
    public func commitSummary(_ revision: Revision) async -> CommitSummary? { await summary(of: revision) }

}

extension GitScope {
    /// The commit `revision` names, such as a pasted SHA, or nil when it names none.
    func summary(of revision: Revision) async -> CommitSummary? {
        guard !revision.rawValue.isEmpty, !revision.rawValue.hasPrefix("-") else { return nil }
        guard let result = try? await runner.run(["log", "-1", "--format=%H%x1f%ct%x1f%an%x1f%s", "--end-of-options", "\(revision)^{commit}", "--"]) else { return nil }
        let fields = result.stdoutString.trimmingCharacters(in: .newlines).split(separator: "\u{1f}", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 4, let seconds = TimeInterval(fields[1]) else { return nil }
        return CommitSummary(id: ObjectName(fields[0]), date: Date(timeIntervalSince1970: seconds), author: fields[2], subject: fields[3])
    }
}

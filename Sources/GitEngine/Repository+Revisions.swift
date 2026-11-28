import Foundation

/// Where git runs: the repository in its common directory, or one worktree in its folder. Revisions resolve where git runs, so `HEAD` is a worktree's own; in the repository it names no worktree's checkout.
protocol GitScope: Sendable {
    var runner: GitRunner { get }
}

extension Repository: GitScope {}

extension Repository {
    /// The full SHA of the commit `revision` names, or nil when it names none. For revisions a user typed: one that starts with a dash is never read as an option.
    public func resolveCommit(_ revision: Revision) async -> ObjectName? { await resolvedCommit(revision) }
    /// The best common ancestor of two commits, or nil when they share none.
    public func mergeBase(_ first: Revision, _ second: Revision) async -> ObjectName? { await mergeBaseOf(first, second) }
    /// The number of commits in `base..tip`, which a rebase from `base` moves.
    public func commitCount(from base: Revision, to tip: Revision) async throws -> Int { try await countCommits(from: base, to: tip) }
}

/// Reading single values: the commit a revision names and a config value.
extension GitScope {
    /// The full SHA of the commit `revision` names; throws git's error when it names none.
    func commitID(of revision: Revision) async throws -> ObjectName {
        ObjectName(try await runner.run(["rev-parse", "--verify", "\(revision)^{commit}"]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func resolvedCommit(_ revision: Revision) async -> ObjectName? {
        guard !revision.rawValue.isEmpty, !revision.rawValue.hasPrefix("-"), let result = try? await runner.run(["rev-parse", "--verify", "--quiet", "--end-of-options", "\(revision)^{commit}"]) else { return nil }
        let sha = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return sha.isEmpty ? nil : ObjectName(sha)
    }

    /// Whether `ancestor` is `descendant` or one of its ancestors.
    func isAncestor(_ ancestor: Revision, of descendant: Revision) async -> Bool {
        (try? await runner.run(["merge-base", "--is-ancestor", ancestor.rawValue, descendant.rawValue])) != nil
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
        return Int(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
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

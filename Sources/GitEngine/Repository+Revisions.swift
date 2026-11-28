import Foundation

/// Reading single values: the commit a revision names and a config value.
extension Repository {
    /// The full SHA of the commit `revision` names; throws git's error when it names none.
    func commitID(of revision: Revision) async throws -> ObjectID {
        ObjectID(try await runner.run(["rev-parse", "--verify", "\(revision)^{commit}"]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The full SHA of the commit `revision` names, or nil when it names none. For revisions a user typed: one that starts with a dash is never read as an option.
    public func resolveCommit(_ revision: Revision) async -> ObjectID? {
        guard !revision.rawValue.isEmpty, !revision.rawValue.hasPrefix("-"), let result = try? await runner.run(["rev-parse", "--verify", "--quiet", "--end-of-options", "\(revision)^{commit}"]) else { return nil }
        let sha = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return sha.isEmpty ? nil : ObjectID(sha)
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
}

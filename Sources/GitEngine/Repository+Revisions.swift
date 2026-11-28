import Foundation

/// Reading single values: the commit a revision names and a config value.
extension Repository {
    /// The full SHA of the commit `revision` names; throws git's error when it names none.
    func commitID(of revision: String) async throws -> String {
        try await runner.run(["rev-parse", "--verify", "\(revision)^{commit}"]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The full SHA of the commit `revision` names, or nil when it names none. For revisions a user typed: one that starts with a dash is never read as an option.
    public func resolveCommit(_ revision: String) async -> String? {
        guard !revision.isEmpty, !revision.hasPrefix("-"), let result = try? await runner.run(["rev-parse", "--verify", "--quiet", "--end-of-options", "\(revision)^{commit}"]) else { return nil }
        let sha = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return sha.isEmpty ? nil : sha
    }

    /// The value git uses for `key`, nil when it is unset or empty; `type` lets git normalize it, such as `bool`.
    func configValue(_ key: String, type: String? = nil) async -> String? {
        let arguments = ["config"] + (type.map { ["--type=\($0)"] } ?? []) + ["--get", key]
        guard let result = try? await runner.run(arguments, accepting: [0, 1]) else { return nil }
        let value = result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

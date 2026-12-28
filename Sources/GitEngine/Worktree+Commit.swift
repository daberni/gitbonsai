import Foundation
import System

extension Worktree {
    /// Commits the index with `message`. `amend` names the commit to replace instead, the one whose message was shown for editing; it must still be HEAD.
    /// The message is passed as it is: lines starting with `#` stay, only surrounding blank lines and trailing spaces go.
    /// `trailers` and, with `signOff`, the committer's `Signed-off-by` are added with `--trailer`, except those the message already has, so amending never repeats them.
    public func commit(message: String, amend: ObjectName? = nil, trailers: [CommitTrailer] = [], signOff: Bool = false) async throws {
        var added = trailers
        if signOff, let signer = await committerIdentity() { added.append(CommitTrailer(key: CommitTrailer.signOffKey, value: signer)) }
        let existing = added.isEmpty ? [] : await self.trailers(of: message)
        let missing = added.filter { trailer in !existing.contains { $0.key.caseInsensitiveCompare(trailer.key) == .orderedSame && $0.value == trailer.value } }
        var arguments = ["commit", "--cleanup=whitespace", "-F", "-"]
        if let amend {
            try await requireHead(amend)
            arguments.append("--amend")
        }
        arguments += missing.flatMap { ["--trailer", $0.line] }
        _ = try await runner.runWrite(arguments, stdin: Data(message.utf8))
    }

    /// Stages every change in the working tree, untracked and deleted files included, with `git add -A`, then commits as `commit(message:…)` without `amend`.
    /// Unmerged paths refuse it before anything is staged: `git add` would mark them resolved with their conflict markers.
    public func commitAll(message: String, trailers: [CommitTrailer] = [], signOff: Bool = false) async throws {
        let unmerged = try await runner.run(["diff", "--name-only", "--diff-filter=U", "-z"])
        guard unmerged.stdout.isEmpty else { throw GitError(arguments: ["add", "-A"], exitCode: 1, stderr: "Resolve the conflicts before committing all changes.") }
        _ = try await runner.runWrite(["add", "-A"])
        try await commit(message: message, trailers: trailers, signOff: signOff)
    }

    /// Rewrites only the message of `commit`, which must still be HEAD, with `git commit --amend --only`: staged changes stay staged and out of the commit. Returns the new HEAD.
    public func amendMessage(_ message: String, of commit: ObjectName) async throws -> ObjectName {
        try await requireHead(commit)
        _ = try await runner.runWrite(["commit", "--amend", "--only", "--cleanup=whitespace", "-F", "-"], stdin: Data(message.utf8))
        return try await self.commit(of: .head)
    }

    /// The text of the file `commit.template` names, without its `#` comment lines, or nil when none is set or it cannot be read.
    /// A relative path counts from the working tree's root, as git reads it for `git commit` run there.
    public func commitTemplate() async -> String? {
        guard let result = try? await runner.run(["config", "--path", "commit.template"]) else { return nil }
        let path = result.stdoutString.trimmingCharacters(in: .newlines)
        guard !path.isEmpty else { return nil }
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: self.path.string, isDirectory: true))
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\n").filter { !$0.hasPrefix("#") }
        let template = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return template.isEmpty ? nil : template
    }

    /// `Name <email>` of the committer as git would record it, from `git var GIT_COMMITTER_IDENT`.
    private func committerIdentity() async -> String? {
        guard let result = try? await runner.run(["var", "GIT_COMMITTER_IDENT"]), let close = result.stdoutString.lastIndex(of: ">") else { return nil }
        return String(result.stdoutString[...close])
    }

    /// The trailers of `message` as `git interpret-trailers --parse` reads them.
    public func trailers(of message: String) async -> [CommitTrailer] {
        guard let result = try? await runner.run(["interpret-trailers", "--parse"], stdin: Data(message.utf8)) else { return [] }
        return TrailerParser.parse(result.stdoutString)
    }

    /// HEAD's commit with its full message, read together so an amend can name the commit the message came from; nil before the first commit.
    public func lastCommit() async -> (id: ObjectName, message: String)? {
        guard let result = try? await runner.run(["log", "-1", "--format=%H%n%B"]) else { return nil }
        let parts = result.stdoutString.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard let id = parts.first, !id.isEmpty else { return nil }
        return (ObjectName(String(id)), parts.dropFirst().joined().trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// How commits are signed according to the git configuration: "GPG", "SSH", "X.509", or nil when they are not.
    public func signingFormat() async -> String? {
        let sign = try? await runner.run(["config", "--bool", "commit.gpgsign"])
        guard sign?.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else { return nil }
        let format = (try? await runner.run(["config", "gpg.format"]))?.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) ?? "openpgp"
        switch format {
        case "ssh": return "SSH"
        case "x509": return "X.509"
        default: return "GPG"
        }
    }

    /// git's amend takes no expected HEAD, so the check runs right before it; git checks its own read of HEAD when it writes the replacement.
    private func requireHead(_ commit: ObjectName) async throws {
        guard try await existingCommit(.head) == commit else { throw GitError(arguments: ["commit", "--amend"], exitCode: 1, stderr: "HEAD has moved since the message was read; nothing was changed.") }
    }
}

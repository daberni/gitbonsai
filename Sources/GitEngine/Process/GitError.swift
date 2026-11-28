import Foundation
import Synchronization
import os

public struct GitError: Error, Sendable, CustomStringConvertible {
    public let arguments: [String]
    public let exitCode: Int32
    public let stderr: String

    public init(arguments: [String], exitCode: Int32, stderr: String) {
        self.arguments = arguments
        self.exitCode = exitCode
        self.stderr = stderr
    }

    public var description: String { "git \(arguments.joined(separator: " ")) failed (\(exitCode)): \(stderr)" }
}

extension GitError {
    static let timeoutExitCode: Int32 = -2

    /// What git's output says went wrong, read once from its `LC_ALL=C` messages; the engine and the app decide by it, and the app names it to the user.
    public var kind: Kind {
        exitCode == Self.timeoutExitCode ? .timedOut : Kind(stderr: stderr)
    }

    /// Cherry-pick, revert or rebase stopped on a conflict and left the operation in progress for the user to resolve. Spans several kinds, and git also says so outside its `error:` lines.
    public var stoppedOnConflict: Bool {
        stderr.contains("could not apply") || stderr.contains("could not revert") || stderr.contains("CONFLICT")
    }

    /// Reads git ≥ 2.38; `hint:` lines and the repeated "Could not apply" line are ignored.
    public enum Kind: Sendable, Equatable {
        /// A rebase or cherry-pick step did not apply; `subject` is empty when git did not name it.
        case couldNotApply(commit: String, subject: String)
        case couldNotRevert(commit: String, subject: String)
        /// A merge stopped with conflicts in these paths.
        case conflicts([String])
        /// Checkout, merge or reset would overwrite local changes or untracked files in these paths.
        case localChangesInTheWay([String])
        /// A rebase refused to start over uncommitted changes.
        case uncommittedChanges
        /// The step became empty, so there is nothing to commit.
        case emptyStep
        /// The remote wanted credentials that neither a credential helper nor the SSH agent supplied; git may not ask for them.
        case authenticationFailed
        /// The remote's host could not be reached: no network, an unknown host, a refused or timed-out connection.
        case unreachable
        /// `git branch -d` refused a branch whose commits would be lost; `-D` deletes it anyway.
        case unmergedBranch
        /// `git worktree remove` refused a worktree with modified or untracked files; `--force` removes it anyway.
        case dirtyWorktree
        /// The remote refused a push because the remote branch has commits the pushed one does not contain.
        case rejectedNonFastForward
        /// A `--force-with-lease` push refused because the remote branch moved since it was last fetched.
        case staleLease
        /// A fast-forward-only pull refused because both sides have new commits.
        case divergedPull
        /// The stash was dropped or popped meanwhile, so there is nothing left to act on.
        case missingStash
        /// `git stash pop --index` gave up because the staged part no longer applies; a plain pop still brings the changes back.
        case indexNotRestorable
        /// `git log` on a branch without any commit yet.
        case unbornBranch
        /// The command was stopped because it did not finish in time.
        case timedOut
        /// Anything else: git's first `fatal:` or `error:` line, or its first line.
        case message(String)

        public init(stderr: String) {
            // Refusals come first and are read anywhere in the output, hints included, as git words some of them only there.
            func says(_ markers: String...) -> Bool { markers.contains { stderr.contains($0) } }
            if let refusal = Self.refusal(says) {
                self = refusal
                return
            }
            let lines = GitOutput.visibleLines(stderr).filter { !$0.hasPrefix("hint:") }
            if let failure = Self.step(in: lines, marker: "could not apply ", make: Kind.couldNotApply) ?? Self.step(in: lines, marker: "could not revert ", make: Kind.couldNotRevert) {
                self = failure
            } else if let index = lines.firstIndex(where: { $0.contains("would be overwritten by") }) {
                self = .localChangesInTheWay(lines[(index + 1)...].prefix { $0.hasPrefix("\t") || $0.hasPrefix("    ") }.map { $0.trimmingCharacters(in: .whitespaces) })
            } else if lines.contains(where: { $0.contains("You have unstaged changes") || $0.contains("Your index contains uncommitted changes") }) {
                self = .uncommittedChanges
            } else if lines.contains(where: { $0.contains("is now empty") || $0.hasPrefix("nothing to commit") || $0.hasPrefix("No changes - did you forget") }) {
                self = .emptyStep
            } else if lines.contains(where: Self.isAuthenticationFailure) {
                self = .authenticationFailed
            } else if lines.contains(where: Self.isUnreachable) {
                self = .unreachable
            } else if case let conflicted = lines.compactMap(Self.conflictPath), !conflicted.isEmpty {
                self = .conflicts(conflicted)
            } else {
                self = .message(Self.firstMessage(in: lines))
            }
        }

        private static func refusal(_ says: (String...) -> Bool) -> Kind? {
            if says("is not fully merged") { return .unmergedBranch }
            if says("contains modified or untracked files") { return .dirtyWorktree }
            if says("[rejected]") && says("non-fast-forward", "fetch first") { return .rejectedNonFastForward }
            if says("stale info") { return .staleLease }
            if says("Not possible to fast-forward", "Diverging branches can't be fast-forwarded") { return .divergedPull }
            if says("is no longer in the stash list") { return .missingStash }
            if says("Conflicts in index", "Try without --index") { return .indexNotRestorable }
            if says("does not have any commits") { return .unbornBranch }
            return nil
        }

        /// git's first `fatal:` or `error:` line without its prefix, or its first line; the words a kind without its own sentence is shown with.
        public static func firstMessage(of stderr: String) -> String {
            firstMessage(in: GitOutput.visibleLines(stderr).filter { !$0.hasPrefix("hint:") })
        }

        private static func firstMessage(in lines: [String]) -> String {
            if let line = lines.first(where: { $0.hasPrefix("fatal: ") || $0.hasPrefix("error: ") }) { return String(line.drop { $0 != " " }.dropFirst()) }
            return lines.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        }

        /// HTTPS without stored credentials ends in "terminal prompts disabled" or "Authentication failed"; SSH without a usable key in "Permission denied (publickey)".
        private static func isAuthenticationFailure(_ line: String) -> Bool {
            let markers = ["terminal prompts disabled", "Authentication failed for", "could not read Username", "could not read Password", "Permission denied (publickey", "Host key verification failed"]
            return markers.contains { line.contains($0) }
        }

        /// curl's, ssh's and the resolver's words for a host that does not answer, as opposed to a refused login or a remote path that is not a repository.
        public static func isUnreachable(_ text: String) -> Bool {
            let markers = ["could not resolve host", "temporary failure in name resolution", "connection refused", "network is unreachable", "no route to host", "timed out", "failed to connect", "connection reset by peer"]
            let lowercased = text.lowercased()
            return markers.contains { lowercased.contains($0) }
        }

        /// "error: could not apply 1a2b3c4... Subject" names the commit and its subject.
        private static func step(in lines: [String], marker: String, make: (String, String) -> Kind) -> Kind? {
            guard let line = lines.first(where: { $0.hasPrefix("error: \(marker)") }) else { return nil }
            let rest = line.dropFirst("error: \(marker)".count)
            let sha = rest.prefix { $0 != "." && $0 != " " }
            let subject = rest.dropFirst(sha.count).drop { $0 == "." || $0 == " " }
            return make(String(sha), String(subject))
        }

        /// "CONFLICT (content): Merge conflict in <path>" and its kin name the path after " in " or at the end.
        private static func conflictPath(_ line: String) -> String? {
            guard line.hasPrefix("CONFLICT") else { return nil }
            if let range = line.range(of: "Merge conflict in ") { return String(line[range.upperBound...]) }
            return line.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) }
        }
    }
}

/// git's output as a terminal shows it.
public enum GitOutput {
    /// Lines as a terminal leaves them: progress overwrites itself with carriage returns, so only the last part of each line stays.
    public static func visibleLines(_ output: String) -> [String] {
        output.split(separator: "\n", omittingEmptySubsequences: false).map { $0.split(separator: "\r").last.map(String.init) ?? "" }
    }

    /// git's output with carriage-return progress collapsed and surrounding blank lines removed.
    public static func visibleText(_ output: String) -> String {
        visibleLines(output).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// What a rebase, cherry-pick or revert reported besides succeeding or stopping, for a quiet line in the status bar.
public struct OperationReport: Sendable, Equatable {
    /// Commits a rebase left out because their changes are already on the new base.
    public var alreadyApplied: Int
    /// Continuing found the step empty after the conflict resolution and skipped it.
    public var skippedEmptyStep: Bool
    /// Local changes carried with `--autostash` conflicted when git applied them at the end; the stash `autostash` stays.
    public var localChangesConflicted = false

    public init(alreadyApplied: Int = 0, skippedEmptyStep: Bool = false) {
        self.alreadyApplied = alreadyApplied
        self.skippedEmptyStep = skippedEmptyStep
    }

    /// Counts git's "skipped previously applied commit" warnings and the "-- patch contents already upstream" lines of `--empty=drop`.
    public init(output: String) {
        let lines = GitOutput.visibleLines(output)
        let skipped = Set(lines.compactMap { line -> String? in
            if line.hasPrefix("warning: skipped previously applied commit ") { return String(line.dropFirst("warning: skipped previously applied commit ".count)) }
            if line.hasPrefix("dropping "), line.hasSuffix("-- patch contents already upstream") { return line.split(separator: " ").dropFirst().first.map(String.init) }
            return nil
        })
        self.init(alreadyApplied: skipped.count)
        localChangesConflicted = Repository.autostashConflicted(output)
    }
}

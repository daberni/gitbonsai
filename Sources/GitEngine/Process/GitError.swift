import Foundation
import Synchronization
import os

public struct GitError: Error, Sendable, CustomStringConvertible {
    /// What git wrote to stderr as a terminal shows it: carriage-return progress collapsed, surrounding blank lines removed.
    public var visibleText: String { stderr.visibleText }

    public let arguments: [String]
    public let exitCode: Int32
    public let stderr: String

    public init(arguments: [String], exitCode: Int32, stderr: String) {
        self.arguments = arguments
        self.exitCode = exitCode
        self.stderr = stderr
    }

    public var description: String { "git \(arguments.joined(separator: " ")) failed (\(exitCode)): \(stderr)" }

    /// Git refused the write before changing anything because local changes were in the way.
    package var isBlockedByLocalChanges: Bool {
        switch kind {
        case .localChangesInTheWay, .uncommittedChanges:
            true
        case .couldNotApply, .couldNotRevert, .conflicts, .emptyStep, .authenticationFailed, .unreachable,
             .unmergedBranch, .dirtyWorktree, .tagAlreadyExists, .rejectedNonFastForward, .staleLease, .divergedPull, .missingStash,
             .refMoved, .indexNotRestorable, .unbornBranch, .notARepository, .timedOut, .message:
            false
        }
    }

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
        /// Git refused to update an existing remote tag.
        case tagAlreadyExists
        /// The remote refused a push because the remote branch has commits the pushed one does not contain.
        case rejectedNonFastForward
        /// A `--force-with-lease` push refused because the remote branch moved since it was last fetched.
        case staleLease
        /// A fast-forward-only pull refused because both sides have new commits.
        case divergedPull
        /// A ref is not at the commit an update expected it at: something else moved it meanwhile.
        case refMoved(Ref)
        /// The stash was dropped or popped meanwhile, so there is nothing left to act on.
        case missingStash
        /// `git stash pop --index` gave up because the staged part no longer applies; a plain pop still brings the changes back.
        case indexNotRestorable
        /// `git log` on a branch without any commit yet.
        case unbornBranch
        /// The folder lies in no repository.
        case notARepository
        /// The command was stopped because it did not finish in time.
        case timedOut
        /// Anything else: git's first `fatal:` or `error:` line, or its first line.
        case message(String)

        public init(stderr: String) {
            if let refusal = Self.refusal(in: stderr) {
                self = refusal
                return
            }
            let lines = stderr.visibleLines.filter { !$0.hasPrefix("hint:") }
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

        /// Some refusals only appear in Git's hints.
        private static func refusal(in stderr: String) -> Kind? {
            func says(_ markers: String...) -> Bool { markers.contains { stderr.contains($0) } }

            for line in stderr.split(separator: "\n") {
                let status = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard status.hasPrefix("! [rejected] ") else { continue }
                if status.hasSuffix(" (already exists)") { return .tagAlreadyExists }
                if status.hasSuffix(" (fetch first)") || status.hasSuffix(" (non-fast-forward)") { return .rejectedNonFastForward }
                if status.hasSuffix(" (stale info)") { return .staleLease }
            }
            if let moved = stderr.firstMatch(of: /cannot lock ref '([^']+)': is at \S+ but expected/), let ref = Ref(rawValue: String(moved.1)) { return .refMoved(ref) }
            if says("is not fully merged") { return .unmergedBranch }
            if says("contains modified or untracked files") { return .dirtyWorktree }
            if says("Not possible to fast-forward", "Diverging branches can't be fast-forwarded") { return .divergedPull }
            if says("is no longer in the stash list") { return .missingStash }
            if says("Conflicts in index", "Try without --index") { return .indexNotRestorable }
            if says("does not have any commits") { return .unbornBranch }
            // A `.git` file that points nowhere is "not a git repository: <path>" and keeps git's words.
            if says("not a git repository (or any") { return .notARepository }
            return nil
        }

        /// git's first `fatal:` or `error:` line without its prefix, or its first line; the words a kind without its own sentence is shown with.
        public static func firstMessage(of stderr: String) -> String {
            firstMessage(in: stderr.visibleLines.filter { !$0.hasPrefix("hint:") })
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

import Foundation

/// What bringing the checked-out branch up to a remote branch did.
public enum BranchUpdateOutcome: Sendable, Equatable {
    /// The branch already contains the remote branch.
    case upToDate
    case fastForwarded
    /// Both sides had commits; they were joined like a pull in `mode` (merge or rebase).
    case joined(mode: PullMode)
    /// Both sides had commits and pulls are configured fast-forward only; nothing changed.
    case notUpdatedDiverged
}

public struct BranchUpdateResult: Sendable, Equatable {
    public let outcome: BranchUpdateOutcome
    /// The command as the user would type it, for the status line; nil when nothing ran.
    public let commandLine: String?
    /// The carried local changes conflicted on their way back; the stash stays as `autostash`.
    public var localChangesConflicted = false
}

/// How the checked-out branch stands against a remote branch before an update.
public enum BranchUpdatePreview: Sendable, Equatable {
    /// Both point at the same commit.
    case same
    /// The remote branch is an older state of the branch; following it drops the commits above it.
    case older
    /// The remote branch has commits the branch lacks. `ownCommits` are those that stay on top after an update.
    case newer(ownCommits: Int)
}

extension Repository {
    /// Brings the branch checked out in this working tree up to `remoteBranch` (such as `origin/topic`) without fetching: the remote branch is the state the user picked in the history.
    /// A fast-forward when possible; otherwise the commits are joined the way a pull in `mode` joins them, local changes carried with `--autostash`.
    /// Never resets. A merge or rebase that stops on conflicts stays for resolving, as a pull's does, and is thrown so that `stoppedOnConflict` holds.
    public func updateCurrentBranch(to remoteBranch: String, mode: PullMode) async throws -> BranchUpdateResult {
        let target = try await runner.run(["rev-parse", "--verify", "\(remoteBranch)^{commit}"]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        // A remote branch moved back to an older state: the commits above it were the remote's, not the branch's own, so a rebase in `git pull --rebase` style follows it there. Merge and fast-forward-only leave the branch, as their pulls do.
        let head = try await branchHeadSHA()
        if head == target { return BranchUpdateResult(outcome: .upToDate, commandLine: nil) }
        var rewound = false
        if await isAncestor(target, of: head) {
            let own = mode == .rebase ? try? await commitsKeptByRebase(onto: remoteBranch) : nil
            guard own == 0 else { return BranchUpdateResult(outcome: .upToDate, commandLine: nil) }
            rewound = true
        }
        let canFastForward = rewound ? false : await isAncestor(head, of: target)
        let arguments: [String]
        let outcome: BranchUpdateOutcome
        if canFastForward {
            arguments = ["merge", "--ff-only", "--autostash", remoteBranch]
            outcome = .fastForwarded
        } else {
            switch mode {
            case .fastForwardOnly: return BranchUpdateResult(outcome: .notUpdatedDiverged, commandLine: nil)
            case .merge: arguments = ["merge", "--ff", "--no-edit", "--autostash", remoteBranch]
            // Like `git pull --rebase`: the remote branch's reflog tells which local commits were taken from it, so a rewritten remote branch does not replay their old copies.
            case .rebase: arguments = ["rebase", "--fork-point", "--autostash", remoteBranch]
            }
            outcome = .joined(mode: mode)
        }
        let commandLine = "git " + arguments.joined(separator: " ")
        do {
            let result = try await runner.runWrite(arguments, environment: ["GIT_EDITOR": "true"])
            return BranchUpdateResult(outcome: outcome, commandLine: commandLine, localChangesConflicted: Self.autostashConflicted(result.stdoutString + "\n" + result.stderr))
        } catch let error as GitError {
            throw await mergeConflictError(from: error) ?? error
        }
    }

    /// How the checked-out branch stands against `remoteBranch` before an update.
    /// Own commits are those a rebase in `git pull --rebase` style would keep: commits the remote branch already had (by its reflog, `--fork-point`) and copies of its commits (same patch) do not count, so a branch whose commits all came from a rewritten remote branch has none.
    public func updatePreview(to remoteBranch: String) async throws -> BranchUpdatePreview {
        let target = try await runner.run(["rev-parse", "--verify", "\(remoteBranch)^{commit}"]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        if try await branchHeadSHA() == target { return .same }
        if await isAncestor(target, of: "HEAD") { return .older }
        return .newer(ownCommits: try await commitsKeptByRebase(onto: remoteBranch))
    }

    private func commitsKeptByRebase(onto remoteBranch: String) async throws -> Int {
        let forkPoint = try? await runner.run(["merge-base", "--fork-point", remoteBranch, "HEAD"]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = forkPoint.flatMap { $0.isEmpty ? nil : $0 }.map { ["^\($0)"] } ?? []
        let result = try await runner.run(["rev-list", "--count", "--cherry-pick", "--right-only", "--no-merges", "\(remoteBranch)...HEAD"] + base)
        return Int(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// Moves the checked-out branch to `remoteBranch`, dropping the commits only it has. `--keep` carries uncommitted changes that do not touch the files that change, and refuses otherwise, so no local change is lost.
    public func resetCurrentBranch(toRemote remoteBranch: String) async throws {
        _ = try await runner.runWrite(["reset", "--keep", remoteBranch])
    }

    private func branchHeadSHA() async throws -> String {
        try await runner.run(["rev-parse", "--verify", "HEAD^{commit}"]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isAncestor(_ ancestor: String, of descendant: String) async -> Bool {
        (try? await runner.run(["merge-base", "--is-ancestor", ancestor, descendant])) != nil
    }
}

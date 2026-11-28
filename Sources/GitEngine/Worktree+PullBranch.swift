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

extension Worktree {
    /// Brings the branch checked out in this working tree up to `remoteBranch` (such as `origin/topic`) without fetching: the remote branch is the state the user picked in the history.
    /// A fast-forward when possible; otherwise the commits are joined the way a pull in `mode` joins them, local changes carried with `--autostash`.
    /// Never resets. A merge or rebase that stops on conflicts stays for resolving, as a pull's does, and is thrown so that `stoppedOnConflict` holds.
    public func pull(from remoteBranch: Ref, mode: PullMode) async throws -> BranchUpdateResult {
        let target = try await commitID(of: remoteBranch.revision)
        // A remote branch moved back to an older state: the commits above it were the remote's, not the branch's own, so a rebase in `git pull --rebase` style follows it there. Merge and fast-forward-only leave the branch, as their pulls do.
        let head = try await branchHeadSHA()
        if head == target { return BranchUpdateResult(outcome: .upToDate, commandLine: nil) }
        var rewound = false
        if await isAncestor(target.revision, of: head.revision) {
            let own = mode == .rebase ? try? await commitsKeptByRebase(onto: remoteBranch) : nil
            guard own == 0 else { return BranchUpdateResult(outcome: .upToDate, commandLine: nil) }
            rewound = true
        }
        let canFastForward = rewound ? false : await isAncestor(head.revision, of: target.revision)
        let arguments: [String]
        let outcome: BranchUpdateOutcome
        if canFastForward {
            arguments = ["merge", "--ff-only", "--autostash", remoteBranch.shortName]
            outcome = .fastForwarded
        } else {
            switch mode {
            case .fastForwardOnly: return BranchUpdateResult(outcome: .notUpdatedDiverged, commandLine: nil)
            case .merge: arguments = ["merge", "--ff", "--no-edit", "--autostash", remoteBranch.shortName]
            // Like `git pull --rebase`: the remote branch's reflog tells which local commits were taken from it, so a rewritten remote branch does not replay their old copies.
            case .rebase: arguments = ["rebase", "--fork-point", "--autostash", remoteBranch.shortName]
            }
            outcome = .joined(mode: mode)
        }
        let commandLine = "git " + arguments.joined(separator: " ")
        do {
            let result = try await runner.runWrite(arguments, environment: ["GIT_EDITOR": "true"])
            return BranchUpdateResult(outcome: outcome, commandLine: commandLine, localChangesConflicted: Repository.autostashConflicted(result.stdoutString + "\n" + result.stderr))
        } catch let error as GitError {
            throw await mergeConflictError(from: error) ?? error
        }
    }

    /// How the checked-out branch stands against `remoteBranch` before an update.
    /// Own commits are those a rebase in `git pull --rebase` style would keep: commits the remote branch already had (by its reflog, `--fork-point`) and copies of its commits (same patch) do not count, so a branch whose commits all came from a rewritten remote branch has none.
    public func updatePreview(to remoteBranch: Ref) async throws -> BranchUpdatePreview {
        let target = try await commitID(of: remoteBranch.revision)
        if try await branchHeadSHA() == target { return .same }
        if await isAncestor(target.revision, of: .head) { return .older }
        return .newer(ownCommits: try await commitsKeptByRebase(onto: remoteBranch))
    }

    private func commitsKeptByRebase(onto remoteBranch: Ref) async throws -> Int {
        let forkPoint = try? await runner.run(["merge-base", "--fork-point", remoteBranch.shortName, "HEAD"]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = forkPoint.flatMap { $0.isEmpty ? nil : $0 }.map { ["^\($0)"] } ?? []
        let result = try await runner.run(["rev-list", "--count", "--cherry-pick", "--right-only", "--no-merges", "\(remoteBranch.shortName)...HEAD"] + base)
        return Int(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// Moves the checked-out branch to `remoteBranch`, dropping the commits only it has. `--keep` carries uncommitted changes that do not touch the files that change, and refuses otherwise, so no local change is lost.
    public func resetCurrentBranch(toRemote remoteBranch: Ref) async throws {
        _ = try await runner.runWrite(["reset", "--keep", remoteBranch.shortName])
    }

    private func branchHeadSHA() async throws -> ObjectName {
        try await commitID(of: "HEAD")
    }
}

/// How a pull joins the upstream's commits with the local ones.
public enum PullMode: Sendable, Hashable, CaseIterable {
    /// Only moves the branch forward; refuses when both sides have new commits.
    case fastForwardOnly
    /// Fast-forwards when possible, otherwise records a merge commit.
    case merge
    /// Replays the local commits on top of the upstream.
    case rebase
}

/// One way to pull the current branch from its upstream.
public struct PullVariant: Sendable, Hashable {
    public let mode: PullMode

    public init(mode: PullMode) {
        self.mode = mode
    }

    /// Every flag is explicit, so `pull.rebase` and `pull.ff` in the user's configuration cannot turn one variant into another.
    /// Local changes always come along with `--autostash`: git stashes them before the pull and applies them afterwards, also after a merge or rebase that stopped on conflicts and was finished later.
    public var arguments: [String] {
        let mode = switch self.mode {
        case .fastForwardOnly: ["--no-rebase", "--ff-only"]
        case .merge: ["--no-rebase", "--ff", "--no-edit"]
        case .rebase: ["--rebase"]
        }
        return ["pull"] + mode + ["--autostash"]
    }

    public var commandLine: String { "git " + arguments.joined(separator: " ") }
}

/// What a pull that succeeded did with the local changes it carried.
public struct PullResult: Sendable, Equatable {
    /// Applying the stashed local changes after the pull conflicted. The conflicts are in the working tree, and the stash stays in the list as `autostash`.
    public let localChangesConflicted: Bool

    public init(localChangesConflicted: Bool) {
        self.localChangesConflicted = localChangesConflicted
    }

    /// git reports a conflicting autostash with exit code 0, so only its message tells: "Applying autostash resulted in conflicts" or "…however applying them resulted in conflicts", wrapped over lines.
    static func parse(_ result: GitCommandResult) -> PullResult {
        PullResult(localChangesConflicted: Repository.autostashConflicted(result.stdoutString + "\n" + result.stderr))
    }
}

extension Worktree {
    /// Pulls the current branch from its upstream. A conflict leaves git's merge or rebase in progress and is thrown so that `stoppedOnConflict` holds.
    @discardableResult
    public func pull(_ variant: PullVariant) async throws -> PullResult {
        do {
            return PullResult.parse(try await runner.runWrite(variant.arguments, environment: ["GIT_EDITOR": "true"]))
        } catch let error as GitError {
            throw await mergeConflictError(from: error) ?? error
        }
    }
}

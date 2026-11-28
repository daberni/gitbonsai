import Foundation

/// Where pulling a local branch has to happen.
public enum BranchPullPlace: Sendable, Equatable {
    /// The branch is checked out in this working tree: the normal pull with its variants.
    case current
    /// The branch is checked out in another worktree, which git refuses to update from here; the pull runs inside it.
    case worktree(Worktree)
    /// Checked out nowhere: only the ref moves.
    case ref
}

/// What pulling a branch that may not be checked out did.
public enum BranchPullOutcome: Sendable, Equatable {
    case fastForwarded(commits: Int)
    /// Nothing to take; `ahead` local commits are not on the upstream yet.
    case upToDate(ahead: Int)
    /// Both sides have new commits. Nothing was changed.
    case diverged(ahead: Int, behind: Int)
}

public struct BranchPullResult: Sendable, Equatable {
    public let place: BranchPullPlace
    public let outcome: BranchPullOutcome
    /// The command as the user would type it, for the status line.
    public let commandLine: String
    /// The pull in another worktree carried its local changes, and applying them again conflicted there; the stash stays.
    public var localChangesConflicted = false
}

public enum BranchPullError: Error, Sendable, Equatable {
    case noUpstream(branch: RefName)
    /// The checked-out branch takes the normal pull, which knows the user's chosen variant.
    case isCurrentBranch(branch: RefName)
}

extension Repository {
    /// Moves a local branch that is checked out nowhere onto its upstream, dropping the commits only it has.
    /// The update is guarded by the branch's current position, so a branch that moved meanwhile is left alone.
    public func resetBranchToUpstream(_ branch: RefName, expecting oldSHA: ObjectName) async throws {
        let target = try await commitID(of: "\(branch.shortName)@{upstream}")
        _ = try await runner.runWrite(["update-ref", "-m", "reset: moving to \(branch.shortName)@{upstream}", branch.rawValue, target.rawValue, oldSHA.rawValue])
    }

    /// The commit a local branch points at.
    public func branchHead(_ branch: RefName) async throws -> ObjectName {
        try await commitID(of: branch.revision)
    }
}

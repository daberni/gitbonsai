import Foundation

/// Where fast-forwarding a local branch to its upstream has to happen.
public enum BranchFastForwardPlace: Sendable, Equatable {
    /// The branch is checked out in this working tree: the normal pull with its variants.
    case current
    /// The branch is checked out in another worktree, which git refuses to update from here; the pull runs inside it.
    case worktree(Worktree)
    /// Checked out nowhere: only the ref moves.
    case ref
}

/// What fast-forwarding a branch that may not be checked out did.
public enum BranchFastForwardOutcome: Sendable, Equatable {
    case fastForwarded(commits: Int)
    /// Nothing to take; `ahead` local commits are not on the upstream yet.
    case upToDate(ahead: Int)
    /// Both sides have new commits. Nothing was changed.
    case diverged(ahead: Int, behind: Int)
}

public struct BranchFastForwardResult: Sendable, Equatable {
    public let place: BranchFastForwardPlace
    public let outcome: BranchFastForwardOutcome
    /// The command as the user would type it, for the status line.
    public let commandLine: String
    /// The pull in another worktree carried its local changes, and applying them again conflicted there; the stash stays.
    public var localChangesConflicted = false
}

public enum BranchFastForwardError: Error, Sendable, Equatable {
    case noUpstream(branch: Ref)
    /// The checked-out branch takes the normal pull, which knows the user's chosen variant.
    case isCurrentBranch(branch: Ref)
}

extension Repository {
    /// Moves a local branch that is checked out nowhere onto its upstream, dropping the commits only it has.
    /// The update is guarded by the branch's current position, so a branch that moved meanwhile is left alone.
    public func resetBranchToUpstream(_ branch: Ref, expecting oldSHA: ObjectName) async throws {
        let target = try await commitID(of: "\(branch.shortName)@{upstream}")
        _ = try await runner.runWrite(["update-ref", "-m", "reset: moving to \(branch.shortName)@{upstream}", branch.rawValue, target.rawValue, oldSHA.rawValue])
    }

    /// The commit a local branch points at.
    public func branchHead(_ branch: Ref) async throws -> ObjectName {
        try await commitID(of: branch.revision)
    }
}

extension Repository {
    /// Where fast-forwarding `branch` has to happen, seen from `worktree`: there, in another worktree that has it checked out, or on the ref alone.
    public func fastForwardPlace(of branch: Ref, from worktree: Worktree) async throws -> BranchFastForwardPlace {
        let worktrees = try await worktrees()
        guard let owner = worktrees.first(where: { $0.branch == branch }) else { return .ref }
        let here = try await Repository.location(containing: worktree.path, gitPath: runner.gitPath).root
        return RealPath.of(owner.path) == RealPath.of(here) ? .current : .worktree(owner)
    }

    /// Fast-forwards a local branch that is not checked out in `worktree` to its upstream, fetching first.
    /// A branch checked out nowhere is updated with `git fetch <remote> refs/heads/<upstream>:refs/heads/<branch>`: one command that fetches, refuses anything but a fast-forward and moves the ref atomically.
    /// A branch checked out in another worktree is pulled there with `--ff-only`, through that working tree's own write queue.
    /// Diverged branches are left alone; the result carries the counts so the caller can offer a way out.
    public func fastForward(_ branch: Ref, from worktree: Worktree) async throws -> BranchFastForwardResult {
        guard let upstream = await upstream(of: branch) else { throw BranchFastForwardError.noUpstream(branch: branch) }
        let place = try await fastForwardPlace(of: branch, from: worktree)
        switch place {
        case .current:
            throw BranchFastForwardError.isCurrentBranch(branch: branch)
        case .ref:
            let arguments = ["fetch", "--no-write-fetch-head", upstream.remote.rawValue, "\(upstream.branch):\(branch)"]
            return try await pull(branch, place: place, commandLine: "git " + arguments.joined(separator: " ")) {
                _ = try await runner.runWrite(arguments)
            }
        case .worktree(let owner):
            let arguments = PullVariant(mode: .fastForwardOnly).arguments
            var conflicted = false
            var result = try await pull(branch, place: place, commandLine: "git -C \(owner.path) " + arguments.joined(separator: " ")) {
                conflicted = PullResult.parse(try await owner.runner.runWrite(arguments, environment: ["GIT_EDITOR": "true"])).localChangesConflicted
            }
            result.localChangesConflicted = conflicted
            return result
        }
    }

    /// Runs one fast-forward attempt and tells moved, up to date and diverged apart from the branch's positions before and after.
    private func pull(_ branch: Ref, place: BranchFastForwardPlace, commandLine: String, _ operation: () async throws -> Void) async throws -> BranchFastForwardResult {
        let before = try await branchHead(branch)
        do {
            try await operation()
        } catch let error as GitError where error.kind == .rejectedNonFastForward || error.kind == .divergedPull {
            // The attempt fetched, so the counts come from the updated remote-tracking branch.
            let counts = await upstream(of: branch)
            let ahead = counts?.ahead ?? 0
            let behind = counts?.behind ?? 0
            let outcome: BranchFastForwardOutcome = behind == 0 ? .upToDate(ahead: ahead) : .diverged(ahead: ahead, behind: behind)
            return BranchFastForwardResult(place: place, outcome: outcome, commandLine: commandLine)
        }
        let after = try await branchHead(branch)
        guard after != before else {
            let ahead = await upstream(of: branch)?.ahead ?? 0
            return BranchFastForwardResult(place: place, outcome: .upToDate(ahead: ahead), commandLine: commandLine)
        }
        let count = try await runner.run(["rev-list", "--count", "\(before)..\(after)"]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return BranchFastForwardResult(place: place, outcome: .fastForwarded(commits: Int(count) ?? 0), commandLine: commandLine)
    }
}

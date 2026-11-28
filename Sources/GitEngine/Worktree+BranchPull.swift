import Foundation

extension Worktree {
    /// Where `branch` would be pulled from here, from the worktrees that have it checked out.
    public func pullPlace(of branch: RefName) async throws -> BranchPullPlace {
        let worktrees = try await repository.worktrees()
        guard let owner = worktrees.first(where: { $0.branch == branch }) else { return .ref }
        let here = try await Repository.location(containing: path, gitPath: runner.gitPath).root
        return RealPath.of(owner.path) == RealPath.of(here) ? .current : .worktree(owner)
    }

    /// Fast-forwards a local branch that is not checked out in this working tree to its upstream, fetching first.
    /// A branch checked out nowhere is updated with `git fetch <remote> refs/heads/<upstream>:refs/heads/<branch>`: one command that fetches, refuses anything but a fast-forward and moves the ref atomically.
    /// A branch checked out in another worktree is pulled there with `--ff-only`, through that working tree's own write queue.
    /// Diverged branches are left alone; the result carries the counts so the caller can offer a way out.
    public func fastForwardBranch(_ branch: RefName) async throws -> BranchPullResult {
        guard let upstream = await repository.upstream(of: branch) else { throw BranchPullError.noUpstream(branch: branch) }
        let place = try await pullPlace(of: branch)
        switch place {
        case .current:
            throw BranchPullError.isCurrentBranch(branch: branch)
        case .ref:
            let arguments = ["fetch", "--no-write-fetch-head", upstream.remote.rawValue, "\(upstream.branch):\(branch)"]
            return try await pull(branch, place: place, commandLine: "git " + arguments.joined(separator: " ")) {
                _ = try await repository.runner.runWrite(arguments)
            }
        case .worktree(let worktree):
            let arguments = PullVariant(mode: .fastForwardOnly).arguments
            var conflicted = false
            var result = try await pull(branch, place: place, commandLine: "git -C \(worktree.path) " + arguments.joined(separator: " ")) {
                conflicted = PullResult.parse(try await worktree.runner.runWrite(arguments, environment: ["GIT_EDITOR": "true"])).localChangesConflicted
            }
            result.localChangesConflicted = conflicted
            return result
        }
    }

    /// Runs one fast-forward attempt and tells moved, up to date and diverged apart from the branch's positions before and after.
    private func pull(_ branch: RefName, place: BranchPullPlace, commandLine: String, _ operation: () async throws -> Void) async throws -> BranchPullResult {
        let before = try await repository.branchHead(branch)
        do {
            try await operation()
        } catch let error as GitError where error.kind == .rejectedNonFastForward || error.kind == .divergedPull {
            // The attempt fetched, so the counts come from the updated remote-tracking branch.
            let counts = await repository.upstream(of: branch)
            let ahead = counts?.ahead ?? 0
            let behind = counts?.behind ?? 0
            let outcome: BranchPullOutcome = behind == 0 ? .upToDate(ahead: ahead) : .diverged(ahead: ahead, behind: behind)
            return BranchPullResult(place: place, outcome: outcome, commandLine: commandLine)
        }
        let after = try await repository.branchHead(branch)
        guard after != before else {
            let ahead = await repository.upstream(of: branch)?.ahead ?? 0
            return BranchPullResult(place: place, outcome: .upToDate(ahead: ahead), commandLine: commandLine)
        }
        let count = try await runner.run(["rev-list", "--count", "\(before)..\(after)"]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return BranchPullResult(place: place, outcome: .fastForwarded(commits: Int(count) ?? 0), commandLine: commandLine)
    }
}

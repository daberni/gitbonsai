import Foundation

/// A branch fast-forward that cannot start.
public enum FastForwardError: Error, Sendable, Equatable {
    /// The branch has no upstream to fast-forward to.
    case noUpstream(branch: Ref)
}

extension Repository {
    /// Fast-forwards `branch`, checked out in no worktree, to `revision` with `git fetch . <commit>:<branch>`: only the ref moves, and git refuses anything but a fast-forward.
    public func fastForward(_ branch: Ref, to revision: Revision) async throws -> BranchUpdate {
        // A SHA as the fetch source: a short name like `origin/topic` matches no ref on `.`, and git then reads the refspec as a deletion of the branch.
        let target = try await commitID(of: revision)
        return try await fastForward(branch, to: target, with: ["fetch", "--no-write-fetch-head", ".", "\(target):\(branch)"])
    }

    /// Fetches the upstream of `branch`, checked out in no worktree, and fast-forwards the branch to it in one command: `git fetch <remote> <upstream>:<branch>`.
    public func fastForwardToUpstream(_ branch: Ref) async throws -> BranchUpdate {
        guard let upstream = await upstream(of: branch) else { throw FastForwardError.noUpstream(branch: branch) }
        return try await fastForward(branch, to: nil, with: ["fetch", "--no-write-fetch-head", upstream.remote.rawValue, "\(upstream.branch):\(branch)"])
    }

    /// Runs one ref-only fast-forward and tells moved, up to date and diverged apart; `target` is known before a local one and read after a fetch.
    private func fastForward(_ branch: Ref, to target: ObjectName?, with arguments: [String]) async throws -> BranchUpdate {
        let commandLine = "git " + arguments.joined(separator: " ")
        let before = try await commitID(of: branch.revision)
        do {
            _ = try await runner.runWrite(arguments)
        } catch let error as GitError where error.kind == .rejectedNonFastForward {
            let other = try await otherSide(of: branch, target)
            let ahead = try await countCommits(from: other.revision, to: before.revision)
            let behind = try await countCommits(from: before.revision, to: other.revision)
            // git also refuses to move a branch back to an older state: with nothing new on the other side the branch is up to date.
            return BranchUpdate(outcome: behind == 0 ? .upToDate(ahead: ahead) : .diverged(ahead: ahead, behind: behind), commandLine: commandLine)
        }
        let after = try await commitID(of: branch.revision)
        guard after != before else {
            var ahead = 0
            if let other = try? await otherSide(of: branch, target) { ahead = (try? await countCommits(from: other.revision, to: before.revision)) ?? 0 }
            return BranchUpdate(outcome: .upToDate(ahead: ahead), commandLine: commandLine)
        }
        return BranchUpdate(outcome: .fastForwarded(commits: try await countCommits(from: before.revision, to: after.revision)), commandLine: commandLine)
    }

    /// The commit the branch was fast-forwarded towards: `target`, or after a fetch its upstream.
    private func otherSide(of branch: Ref, _ target: ObjectName?) async throws -> ObjectName {
        if let target { return target }
        return try await commitID(of: Revision("\(branch.shortName)@{upstream}"))
    }

    /// Moves a branch that is checked out nowhere to `revision` with `git update-ref`, whatever the commits in between; the commits only it had are dropped.
    /// The update is guarded by the branch's current position, so a branch that moved meanwhile is left alone.
    public func updateBranch(_ branch: Ref, to revision: Revision, expecting oldSHA: ObjectName) async throws {
        let target = try await commitID(of: revision)
        _ = try await runner.runWrite(["update-ref", "-m", "reset: moving to \(revision)", branch.rawValue, target.rawValue, oldSHA.rawValue])
    }

    /// The commit a local branch points at.
    public func branchHead(_ branch: Ref) async throws -> ObjectName {
        try await commitID(of: branch.revision)
    }
}

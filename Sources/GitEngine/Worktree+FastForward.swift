import Foundation

public enum FastForwardError: Error, Sendable, Equatable {
    /// The branch has commits the target does not have; nothing was changed.
    case notFastForward(branch: Ref)
    /// The branch already contains the target.
    case upToDate(branch: Ref)
    /// HEAD is detached; only a checked-out branch is fast-forwarded.
    case detachedHead
    /// The branch is the one checked out here; it moves with `fastForwardCurrentBranch(to:)`.
    case isCurrentBranch(branch: Ref)
}

public struct FastForwardResult: Sendable, Equatable {
    public let branch: Ref
    public let commits: Int
    /// The command as the user would type it, for the status line.
    public let commandLine: String
    /// Local changes came along with `--autostash` and conflicted on their way back; the conflicts are in the working tree and the stash `autostash` stays.
    public var localChangesConflicted = false
}

extension Worktree {
    /// Moves the checked-out branch forward to `revision` (a branch, tag, remote branch or full SHA) with `git merge --ff-only`.
    /// A target the branch already contains, or one it has diverged from, is refused before anything runs.
    /// Local changes always come along (`--autostash`), as with pull; when they conflict on their way back, the result says so.
    public func fastForwardCurrentBranch(to revision: Revision) async throws -> FastForwardResult {
        guard let branch = await currentBranchRef() else { throw FastForwardError.detachedHead }
        let before = try await repository.branchHead(branch)
        let target = try await commitID(of: revision)
        guard before != target, await !isAncestor(target.revision, of: before.revision) else { throw FastForwardError.upToDate(branch: branch) }
        guard await isAncestor(before.revision, of: target.revision) else { throw FastForwardError.notFastForward(branch: branch) }
        let arguments = ["merge", "--ff-only", "--autostash", revision.rawValue]
        let result = try await runner.runWrite(arguments)
        let after = try await repository.branchHead(branch)
        let count = try await runner.run(["rev-list", "--count", "\(before)..\(after)"]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return FastForwardResult(branch: branch, commits: Int(count) ?? 0, commandLine: "git " + arguments.joined(separator: " "), localChangesConflicted: Repository.autostashConflicted(result.stdoutString + "\n" + result.stderr))
    }

    /// Moves another local branch forward to the commit HEAD points at, without a checkout.
    /// A branch checked out nowhere is updated with `git fetch . HEAD:refs/heads/<branch>`, which refuses anything but a fast-forward; one checked out in another worktree is merged there with `--ff-only`, so its files move with it.
    public func fastForwardBranchToHead(_ branch: Ref) async throws -> (result: FastForwardResult, place: BranchFastForwardPlace) {
        let place = try await repository.fastForwardPlace(of: branch, from: self)
        if case .current = place { throw FastForwardError.isCurrentBranch(branch: branch) }
        let head = try await commitID(of: "HEAD")
        let before = try await repository.branchHead(branch)
        guard before != head, await !isAncestor(head.revision, of: before.revision) else { throw FastForwardError.upToDate(branch: branch) }
        guard await isAncestor(before.revision, of: head.revision) else { throw FastForwardError.notFastForward(branch: branch) }
        let commandLine: String
        switch place {
        case .current, .ref:
            let arguments = ["fetch", "--no-write-fetch-head", ".", "HEAD:\(branch)"]
            _ = try await runner.runWrite(arguments)
            commandLine = "git " + arguments.joined(separator: " ")
        case .worktree(let worktree):
            let arguments = ["merge", "--ff-only", head.rawValue]
            _ = try await worktree.runner.runWrite(arguments)
            commandLine = "git -C \(worktree.path) " + arguments.joined(separator: " ")
        }
        let after = try await repository.branchHead(branch)
        let count = try await runner.run(["rev-list", "--count", "\(before)..\(after)"]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return (FastForwardResult(branch: branch, commits: Int(count) ?? 0, commandLine: commandLine), place)
    }
}

import Foundation

/// What a checkout switches to.
public enum CheckoutTarget: Sendable, Hashable {
    case localBranch(Ref)
    /// The branch as `remote` names it (`refs/heads/…`); the local branch of the same name is checked out, created to track it when missing.
    case remoteBranch(remote: Remote, branch: Ref)
    /// A new local branch at `revision`, created by the switch; fails when the branch exists.
    case newBranch(Ref, at: Revision)
    /// Detached HEAD at a commit.
    case commit(ObjectName)

    /// How the target reads in a stash message and the command log: the branch name or the short SHA.
    public var label: String {
        switch self {
        case .localBranch(let branch), .newBranch(let branch, _): branch.shortName
        case .remoteBranch(let remote, let branch): "\(remote)/\(branch.shortName)"
        case .commit(let sha): sha.short
        }
    }
}

extension Worktree {
    /// Switches the working tree to the branch or detached commit named by `target`.
    public func switchTo(_ target: CheckoutTarget) async throws {
        switch target {
        case .localBranch(let branch):
            _ = try await runner.runWrite(["switch", branch.shortName])
        case .remoteBranch(let remote, let branch):
            let name = branch.shortName
            let localExists = try await existingCommit(Ref.localBranch(name).revision) != nil
            _ = try await runner.runWrite(localExists ? ["switch", name] : ["switch", "-c", name, "--track", "\(remote)/\(name)"])
        case .newBranch(let branch, let revision):
            _ = try await runner.runWrite(["switch", "-c", branch.shortName, revision.rawValue])
        case .commit(let sha):
            _ = try await runner.runWrite(["switch", "--detach", sha.rawValue])
        }
    }
}

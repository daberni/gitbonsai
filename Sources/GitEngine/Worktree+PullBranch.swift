import Foundation

/// How a pull integrates the upstream's commits with the local ones.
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

/// What bringing a branch up to other commits did: a pull, an integration of a picked revision or a fast-forward of a branch.
public enum BranchUpdateOutcome: Sendable, Equatable {
    /// The branch already contains the commits; `ahead` of its own are on top.
    case upToDate(ahead: Int)
    case fastForwarded(commits: Int)
    /// Both sides had commits; a merge or rebase integrated them.
    case integrated(PullMode)
    /// Both sides have commits and only a fast-forward was allowed; nothing changed.
    case diverged(ahead: Int, behind: Int)
}

public struct BranchUpdate: Sendable, Equatable {
    public let outcome: BranchUpdateOutcome
    /// The command as the user would type it, for the status line; nil when nothing ran.
    public let commandLine: String?
    /// Local changes came along with `--autostash` and conflicted on their way back; the conflicts are in the working tree and the stash `autostash` stays.
    public var localChangesConflicted = false

    public init(outcome: BranchUpdateOutcome, commandLine: String?, localChangesConflicted: Bool = false) {
        self.outcome = outcome
        self.commandLine = commandLine
        self.localChangesConflicted = localChangesConflicted
    }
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
    /// Fetches and integrates the current branch's upstream, as `git pull` does. A conflict leaves git's merge or rebase in progress and is thrown so that `stoppedOnConflict` holds.
    @discardableResult
    public func pull(_ variant: PullVariant) async throws -> BranchUpdate {
        let before = try? await commit(of: .head)
        let result: GitCommandResult
        do {
            result = try await runner.runWrite(variant.arguments, environment: ["GIT_EDITOR": "true"])
        } catch let error as GitError {
            throw await mergeConflictError(from: error) ?? error
        }
        let conflicted = Worktree.autostashConflicted(result.stdoutString + "\n" + result.stderr)
        return BranchUpdate(outcome: await outcome(from: before), commandLine: variant.commandLine, localChangesConflicted: conflicted)
    }

    /// Integrates `revision`, such as a remote-tracking branch picked in the history or a commit to fast-forward to, into the checked-out branch without fetching; the second half of a pull.
    /// A fast-forward when possible; otherwise the commits are integrated the way a pull in `mode` does it, local changes carried with `--autostash`. `.fastForwardOnly` leaves diverged branches alone.
    /// Never resets. A merge or rebase that stops on conflicts stays for resolving, as a pull's does, and is thrown so that `stoppedOnConflict` holds.
    public func integrate(_ revision: Revision, mode: PullMode) async throws -> BranchUpdate {
        let target = try await commit(of: revision)
        let head = try await commit(of: .head)
        if head == target { return BranchUpdate(outcome: .upToDate(ahead: 0), commandLine: nil) }
        // A remote branch moved back to an older state: the commits above it were the remote's, not the branch's own, so a rebase in `git pull --rebase` style follows it there. Merge and fast-forward-only leave the branch, as their pulls do.
        var rewound = false
        if try await isAncestor(target.revision, of: head.revision) {
            let own = mode == .rebase ? try? await commitsKeptByRebase(onto: revision) : nil
            guard own == 0 else { return BranchUpdate(outcome: .upToDate(ahead: try await countCommits(from: target.revision, to: head.revision)), commandLine: nil) }
            rewound = true
        }
        let canFastForward = rewound ? false : try await isAncestor(head.revision, of: target.revision)
        let arguments: [String]
        if canFastForward {
            arguments = ["merge", "--ff-only", "--autostash", revision.rawValue]
        } else {
            switch mode {
            case .fastForwardOnly:
                let ahead = try await countCommits(from: target.revision, to: head.revision)
                let behind = try await countCommits(from: head.revision, to: target.revision)
                return BranchUpdate(outcome: .diverged(ahead: ahead, behind: behind), commandLine: nil)
            case .merge: arguments = ["merge", "--ff", "--no-edit", "--autostash", revision.rawValue]
            // Like `git pull --rebase`: the remote branch's reflog tells which local commits were taken from it, so a rewritten remote branch does not replay their old copies.
            case .rebase: arguments = ["rebase", "--fork-point", "--autostash", revision.rawValue]
            }
        }
        let commandLine = "git " + arguments.joined(separator: " ")
        let result: GitCommandResult
        do {
            result = try await runner.runWrite(arguments, environment: ["GIT_EDITOR": "true"])
        } catch let error as GitError {
            throw await mergeConflictError(from: error) ?? error
        }
        let outcome: BranchUpdateOutcome = canFastForward ? .fastForwarded(commits: try await countCommits(from: head.revision, to: target.revision)) : .integrated(mode)
        return BranchUpdate(outcome: outcome, commandLine: commandLine, localChangesConflicted: Worktree.autostashConflicted(result.stdoutString + "\n" + result.stderr))
    }

    /// What a pull did, read from where HEAD was before it and is now.
    private func outcome(from before: ObjectName?) async -> BranchUpdateOutcome {
        guard let before, let after = try? await commit(of: .head), after != before else { return .upToDate(ahead: 0) }
        guard (try? await isAncestor(before.revision, of: after.revision)) != false else { return .integrated(.rebase) }
        let firstParent = try? await commit(of: Revision("\(after)^1"))
        let isMerge = (try? await commit(of: Revision("\(after)^2"))) != nil && firstParent == before
        if isMerge { return .integrated(.merge) }
        return .fastForwarded(commits: (try? await countCommits(from: before.revision, to: after.revision)) ?? 0)
    }

    /// How the checked-out branch stands against `remoteBranch` before an update.
    /// Own commits are those a rebase in `git pull --rebase` style would keep: commits the remote branch already had (by its reflog, `--fork-point`) and copies of its commits (same patch) do not count, so a branch whose commits all came from a rewritten remote branch has none.
    public func updatePreview(to remoteBranch: Ref) async throws -> BranchUpdatePreview {
        let target = try await commit(of: remoteBranch.revision)
        if try await commit(of: .head) == target { return .same }
        if try await isAncestor(target.revision, of: .head) { return .older }
        return .newer(ownCommits: try await commitsKeptByRebase(onto: remoteBranch.revision))
    }

    private func commitsKeptByRebase(onto remoteBranch: Revision) async throws -> Int {
        let forkPoint = try? await runner.run(["merge-base", "--fork-point", remoteBranch.rawValue, "HEAD"]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = forkPoint.flatMap { $0.isEmpty ? nil : $0 }.map { ["^\($0)"] } ?? []
        let result = try await runner.run(["rev-list", "--count", "--cherry-pick", "--right-only", "--no-merges", "\(remoteBranch.rawValue)...HEAD"] + base)
        return Int(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

}

extension Worktree {
    /// git reports changes carried with `--autostash` that conflicted on their way back with exit code 0, so only its message tells: "Applying autostash resulted in conflicts" or "…however applying them resulted in conflicts", wrapped over lines.
    /// The conflicts are then in the working tree, and the stash stays as `autostash`.
    static func autostashConflicted(_ output: String) -> Bool {
        output.replacingOccurrences(of: "\n", with: " ").contains("resulted in conflicts")
    }
}

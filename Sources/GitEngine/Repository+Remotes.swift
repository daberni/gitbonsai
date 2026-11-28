import Foundation

/// What a fetch reaches and whether it removes remote branches that are gone on the remote.
public enum FetchVariant: Sendable, Hashable {
    /// Every remote, pruning gone branches.
    case allRemotes
    case remote(RemoteName, prune: Bool)
    /// Every remote's tags in addition to its branches.
    case tags

    public var arguments: [String] {
        switch self {
        case .allRemotes: ["fetch", "--all", "--prune"]
        // Explicit both ways: `fetch.prune` in the user's configuration would otherwise decide.
        case .remote(let name, let prune): ["fetch", prune ? "--prune" : "--no-prune", name.rawValue]
        case .tags: ["fetch", "--all", "--tags"]
        }
    }

    /// The command as the user would type it, for the status line and tooltips.
    public var commandLine: String { "git " + arguments.joined(separator: " ") }
}

/// Where the current branch pulls from and pushes to, and how far the two have moved apart.
public struct Upstream: Sendable, Equatable {
    public let remote: RemoteName
    /// The branch as the remote names it, `refs/heads/…`.
    public let branch: Ref
    /// Commits only on the local branch and only on the upstream; nil when the remote-tracking branch does not exist (never fetched, or gone).
    public let ahead: Int?
    public let behind: Int?

    public init(remote: RemoteName, branch: Ref, ahead: Int?, behind: Int?) {
        self.remote = remote
        self.branch = branch
        self.ahead = ahead
        self.behind = behind
    }

    /// The remote-tracking branch that stands for it here, `refs/remotes/<remote>/<branch>`.
    public var trackingBranch: Ref { .remoteBranch(branch.shortName, on: remote) }
}

/// One push of the push menu or the first-push sheet.
public enum PushVariant: Sendable, Hashable {
    /// Local branch `branch` to `remoteBranch` (`refs/heads/…` as the remote names it) on `remote`; `setUpstream` records that as its upstream, `forceWithLease` overwrites the remote branch only if it still is where the remote-tracking branch says.
    case branch(Ref, remote: RemoteName, remoteBranch: Ref, setUpstream: Bool, forceWithLease: Bool)
    /// Every local tag that the remote lacks.
    case tags(remote: RemoteName)

    public var arguments: [String] {
        switch self {
        case .branch(let branch, let remote, let remoteBranch, let setUpstream, let forceWithLease):
            ["push"] + (setUpstream ? ["-u"] : []) + (forceWithLease ? ["--force-with-lease"] : []) + [remote.rawValue, "\(branch):\(remoteBranch)"]
        case .tags(let remote):
            ["push", remote.rawValue, "--tags"]
        }
    }

    public var commandLine: String { "git " + arguments.joined(separator: " ") }
}

extension Repository {
    /// The configured remotes in git's order, including those that have no fetched branch yet.
    public func remotes() async throws -> [RemoteName] {
        try await runner.run(["remote"]).stdoutString.split(separator: "\n").map { RemoteName(String($0)) }
    }

    public func fetch(_ variant: FetchVariant) async throws {
        _ = try await runner.runWithoutIndex(variant.arguments)
    }

    /// The upstream that `branch.<name>.remote` and `branch.<name>.merge` configure for a local branch, or nil.
    public func upstream(of branch: Ref) async -> Upstream? {
        let name = branch.shortName
        guard let remote = await configValue("branch.\(name).remote"), let merge = await configValue("branch.\(name).merge") else { return nil }
        let remoteBranch = merge.hasPrefix("refs/") ? Ref(parsed: merge) : .localBranch(merge)
        let counts = try? await runner.run(["rev-list", "--left-right", "--count", "\(branch)...\(name)@{upstream}"])
        let numbers = counts?.stdoutString.split(whereSeparator: \.isWhitespace).compactMap { Int($0) } ?? []
        return Upstream(remote: RemoteName(remote), branch: remoteBranch, ahead: numbers.count == 2 ? numbers[0] : nil, behind: numbers.count == 2 ? numbers[1] : nil)
    }

    /// The pull mode that `git pull` without flags would use: `pull.rebase` first, then `pull.ff`. Without either it is fast-forward only.
    public func defaultPullMode() async -> PullMode {
        if let rebase = await configValue("pull.rebase", type: "bool-or-str") {
            if rebase != "false" { return .rebase }
            return await configValue("pull.ff", type: "bool-or-str") == "only" ? .fastForwardOnly : .merge
        }
        switch await configValue("pull.ff", type: "bool-or-str") {
        case "only", nil: return .fastForwardOnly
        default: return .merge
        }
    }

    public func push(_ variant: PushVariant) async throws {
        _ = try await runner.runWithoutIndex(variant.arguments)
    }
}

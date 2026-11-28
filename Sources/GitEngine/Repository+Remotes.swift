import Foundation

/// A configured remote.
public struct Remote: Sendable, Hashable, Identifiable {
    public var id: RemoteName { name }
    public let name: RemoteName
    /// The fetch URL; nil for a remote configured without one.
    public let url: String?

    public init(name: RemoteName, url: String?) {
        self.name = name
        self.url = url
    }
}

/// What a fetch reaches and whether it removes remote branches that are gone on the remote.
public enum FetchVariant: Sendable, Hashable {
    /// Every remote, pruning gone branches.
    case allRemotes
    case remote(RemoteName, prune: Bool)
    /// Every remote's tags in addition to its branches.
    case tags
    /// One tag from `remote` and nothing else: `--no-tags` keeps git from following other tags along; an existing local tag of that name is not overwritten.
    case tag(Ref, remote: RemoteName)

    public var arguments: [String] {
        switch self {
        case .allRemotes: ["fetch", "--all", "--prune"]
        // Explicit both ways: `fetch.prune` in the user's configuration would otherwise decide.
        case .remote(let name, let prune): ["fetch", prune ? "--prune" : "--no-prune", name.rawValue]
        case .tags: ["fetch", "--all", "--tags"]
        case .tag(let tag, let remote): ["fetch", "--no-tags", remote.rawValue, "\(tag):\(tag)"]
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
    /// One tag; `force` replaces a tag of the same name that points elsewhere on the remote.
    case tag(Ref, remote: RemoteName, force: Bool)
    /// Deletes `ref` on `remote`, by its full name as the remote names it (`refs/heads/…`, `refs/tags/…`), so a branch and a tag of the same name never stand in for each other; a deleted branch's remote-tracking branch goes too.
    case delete(Ref, remote: RemoteName)

    public var arguments: [String] {
        switch self {
        case .branch(let branch, let remote, let remoteBranch, let setUpstream, let forceWithLease):
            ["push"] + (setUpstream ? ["-u"] : []) + (forceWithLease ? ["--force-with-lease"] : []) + [remote.rawValue, "\(branch):\(remoteBranch)"]
        case .tags(let remote):
            ["push", remote.rawValue, "--tags"]
        case .tag(let tag, let remote, let force):
            ["push"] + (force ? ["--force"] : []) + [remote.rawValue, tag.rawValue]
        case .delete(let ref, let remote):
            ["push", remote.rawValue, "--delete", ref.rawValue]
        }
    }

    public var commandLine: String { "git " + arguments.joined(separator: " ") }
}

extension Repository {
    /// The configured remotes in configuration order, including those that have no fetched branch yet, with their fetch URL.
    public func remotes() async throws -> [Remote] {
        // Exit code 1 means no remote is configured.
        let config = try await runner.run(["config", "-z", "--get-regexp", #"^remote\."#], accepting: [0, 1])
        return Self.parseRemotes(config.stdout)
    }

    /// `remote.<name>.<key>\n<value>\0` per entry; a name may contain dots, the key never does. A remote with several URLs keeps its first.
    static func parseRemotes(_ data: Data) -> [Remote] {
        var names: [RemoteName] = []
        var urls: [RemoteName: String] = [:]
        for record in data.split(separator: 0) {
            let text = String(decoding: record, as: UTF8.self)
            let key = text.prefix { $0 != "\n" }
            guard key.hasPrefix("remote."), let dot = key.lastIndex(of: "."), dot > key.index(key.startIndex, offsetBy: "remote".count) else { continue }
            let name = RemoteName(String(key[key.index(key.startIndex, offsetBy: "remote.".count)..<dot]))
            guard !name.rawValue.isEmpty else { continue }
            if !names.contains(name) { names.append(name) }
            if key[key.index(after: dot)...] == "url", urls[name] == nil, let newline = text.firstIndex(of: "\n") {
                urls[name] = String(text[text.index(after: newline)...])
            }
        }
        return names.map { Remote(name: $0, url: urls[$0]) }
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

/// Adding, renaming, re-pointing and removing remotes with `git remote`.
extension Repository {
    /// Whether git accepts `name` for a new remote: its branches must be valid under `refs/remotes/<name>/`, as `git remote add` checks it.
    public func isValidRemoteName(_ name: RemoteName) async -> Bool {
        guard !name.rawValue.isEmpty, !name.rawValue.hasPrefix("-") else { return false }
        return (try? await runner.run(["check-ref-format", "refs/remotes/\(name)/test"])) != nil
    }

    /// Adds remote `name` with `url`; nothing is fetched. Fails when the remote exists.
    public func addRemote(_ name: RemoteName, url: String) async throws {
        _ = try await runner.runWrite(["remote", "add", "--", name.rawValue, url])
    }

    /// Renames remote `name`; its remote-tracking branches and the upstreams of local branches follow.
    public func renameRemote(_ name: RemoteName, to newName: RemoteName) async throws {
        _ = try await runner.runWrite(["remote", "rename", "--", name.rawValue, newName.rawValue])
    }

    /// Replaces the fetch and push URL of remote `name`.
    public func setRemoteURL(_ name: RemoteName, url: String) async throws {
        _ = try await runner.runWrite(["remote", "set-url", "--", name.rawValue, url])
    }

    /// Removes remote `name` with its remote-tracking branches and its configuration; local branches that tracked it lose their upstream.
    public func removeRemote(_ name: RemoteName) async throws {
        _ = try await runner.runWrite(["remote", "remove", "--", name.rawValue])
    }

    /// Removes remote `name` like `removeRemote` and returns what it removed, so that `restoreRemote` can bring it back.
    public func removeRemoteKeepingConfig(_ name: RemoteName) async throws -> RemovedRemote {
        let removed = RemovedRemote(name: name, entries: await configEntries(matching: "^remote\\.\(NSRegularExpression.escapedPattern(for: name.rawValue))\\."), upstreams: await branchesTracking(name), refs: await trackingRefs(of: name))
        try await removeRemote(name)
        return removed
    }

    /// True while no remote of that name has been added since it was removed.
    public func canRestoreRemote(_ removed: RemovedRemote) async -> Bool {
        let names = ((try? await remotes()) ?? []).map(\.name)
        return !names.contains(removed.name)
    }

    /// Writes the remote's configuration, the upstreams of the branches that tracked it and its remote-tracking branches back, then fetches it to bring them up to date.
    /// A failed fetch, for example offline, leaves the remote as it was at removal; it is not reported.
    public func restoreRemote(_ removed: RemovedRemote) async throws {
        guard await canRestoreRemote(removed) else { throw GitError(arguments: ["remote"], exitCode: 1, stderr: "A remote named \(removed.name) exists again; there is nothing to undo.") }
        for entry in removed.entries + removed.upstreams {
            _ = try await runner.runWrite(["config", "--add", entry.key, entry.value])
        }
        let direct = removed.refs.filter { $0.symref == nil }.map { "create \($0.name) \($0.id)\n" }
        if !direct.isEmpty {
            _ = try await runner.runWrite(["update-ref", "--stdin"], stdin: Data(("start\n" + direct.joined() + "commit\n").utf8))
        }
        for ref in removed.refs {
            if let target = ref.symref { _ = try await runner.runWrite(["symbolic-ref", ref.name.rawValue, target.rawValue]) }
        }
        _ = try? await fetch(.remote(removed.name, prune: false))
    }

    private func trackingRefs(of remote: RemoteName) async -> [RemovedRemote.TrackingBranch] {
        guard let result = try? await runner.run(["for-each-ref", "--format=%(refname)%00%(objectname)%00%(symref)", "refs/remotes/\(remote)/"]) else { return [] }
        return result.stdoutString.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { return nil }
            return RemovedRemote.TrackingBranch(name: Ref(parsed: parts[0]), id: ObjectName(parts[1]), symref: parts[2].isEmpty ? nil : Ref(parsed: parts[2]))
        }
    }

    /// The branches whose upstream is `remote`, as their `branch.<name>.remote` and `branch.<name>.merge` entries.
    private func branchesTracking(_ remote: RemoteName) async -> [RemovedRemote.Entry] {
        let remotes = await configEntries(matching: "^branch\\..*\\.remote$").filter { $0.value == remote.rawValue }
        var entries: [RemovedRemote.Entry] = []
        for entry in remotes {
            let branch = String(entry.key.dropFirst("branch.".count).dropLast(".remote".count))
            entries.append(entry)
            entries += await configEntries(matching: "^branch\\.\(NSRegularExpression.escapedPattern(for: branch))\\.merge$")
        }
        return entries
    }

    /// Local configuration entries whose key matches `pattern`, in file order; multi-valued keys keep every value.
    private func configEntries(matching pattern: String) async -> [RemovedRemote.Entry] {
        guard let result = try? await runner.run(["config", "--local", "-z", "--get-regexp", pattern]) else { return [] }
        return result.stdoutString.split(separator: "\0").compactMap { record in
            let parts = record.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = parts.first else { return nil }
            return RemovedRemote.Entry(key: String(key), value: parts.count > 1 ? String(parts[1]) : "")
        }
    }
}

/// A removed remote's configuration and the upstreams that pointed at it, enough to add it back as it was.
public struct RemovedRemote: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public let key: String
        public let value: String
    }

    /// A remote-tracking branch; `symref` is the target of a symbolic one such as `refs/remotes/origin/HEAD`.
    public struct TrackingBranch: Sendable, Equatable {
        public let name: Ref
        public let id: ObjectName
        public let symref: Ref?
    }

    public let name: RemoteName
    public let entries: [Entry]
    public let upstreams: [Entry]
    public let refs: [TrackingBranch]
}

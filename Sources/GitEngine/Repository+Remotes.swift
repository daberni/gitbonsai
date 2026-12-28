import Foundation

/// What a fetch reaches and whether it removes remote branches that are gone on the remote.
public enum FetchVariant: Sendable, Hashable {
    /// Every remote, pruning gone branches.
    case allRemotes
    case remote(Remote, prune: Bool)
    /// Every remote's tags in addition to its branches.
    case tags
    /// One tag from `remote` and nothing else: `--no-tags` keeps git from following other tags along; an existing local tag of that name is not overwritten.
    case tag(Ref, remote: Remote)

    public var arguments: [String] {
        switch self {
        case .allRemotes: ["fetch", "--all", "--prune"]
        // Explicit both ways: `fetch.prune` in the user's configuration would otherwise decide.
        case .remote(let name, let prune): ["fetch", prune ? "--prune" : "--no-prune", name.name]
        case .tags: ["fetch", "--all", "--tags"]
        case .tag(let tag, let remote): ["fetch", "--no-tags", remote.name, "\(tag):\(tag)"]
        }
    }

    /// The command as the user would type it, for the status line and tooltips.
    public var commandLine: String { "git " + arguments.joined(separator: " ") }
}

/// Where a branch pulls from and pushes to: a branch on a remote, which the repository follows as a remote-tracking branch.
public struct Upstream: Sendable, Hashable {
    public let remote: Remote
    /// The branch as the remote names it, `refs/heads/…`.
    public let branch: Ref

    public init(remote: Remote, branch: Ref) {
        self.remote = remote
        self.branch = branch
    }

    /// The remote-tracking branch that stands for it here, `refs/remotes/<remote>/<branch>`.
    public var trackingBranch: Ref { .remoteBranch(branch.shortName, on: remote) }
}

/// One push of the push menu or the first-push sheet.
public enum PushVariant: Sendable, Hashable {
    /// Local branch `branch` to `remoteBranch` (`refs/heads/…` as the remote names it) on `remote`; `setUpstream` records that as its upstream, `forceWithLease` overwrites the remote branch only if it still is where the remote-tracking branch says.
    case branch(Ref, remote: Remote, remoteBranch: Ref, setUpstream: Bool, forceWithLease: Bool)
    /// Every local tag that the remote lacks.
    case tags(remote: Remote)
    /// One tag; `force` replaces a tag of the same name that points elsewhere on the remote.
    case tag(Ref, remote: Remote, force: Bool)
    /// Deletes `ref` on `remote`, by its full name as the remote names it (`refs/heads/…`, `refs/tags/…`), so a branch and a tag of the same name never stand in for each other; a deleted branch's remote-tracking branch goes too.
    case delete(Ref, remote: Remote)

    public var arguments: [String] {
        switch self {
        case .branch(let branch, let remote, let remoteBranch, let setUpstream, let forceWithLease):
            ["push"] + (setUpstream ? ["-u"] : []) + (forceWithLease ? ["--force-with-lease"] : []) + [remote.name, "\(branch):\(remoteBranch)"]
        case .tags(let remote):
            ["push", remote.name, "--tags"]
        case .tag(let tag, let remote, let force):
            ["push"] + (force ? ["--force"] : []) + [remote.name, tag.rawValue]
        case .delete(let ref, let remote):
            ["push", remote.name, "--delete", ref.rawValue]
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
    private static func parseRemotes(_ data: Data) -> [Remote] {
        var names: [String] = []
        var urls: [String: String] = [:]
        for record in data.split(separator: 0) {
            let text = String(decoding: record, as: UTF8.self)
            let key = text.prefix { $0 != "\n" }
            guard key.hasPrefix("remote."), let dot = key.lastIndex(of: "."), dot > key.index(key.startIndex, offsetBy: "remote".count) else { continue }
            let name = String(key[key.index(key.startIndex, offsetBy: "remote.".count)..<dot])
            guard !name.isEmpty else { continue }
            if !names.contains(name) { names.append(name) }
            if key[key.index(after: dot)...] == "url", urls[name] == nil, let newline = text.firstIndex(of: "\n") {
                urls[name] = String(text[text.index(after: newline)...])
            }
        }
        return names.map { Remote($0, url: urls[$0]) }
    }

    /// Fetches; with `progress`, git reports its transfer as it goes (`--progress`), which it otherwise does only on a terminal.
    public func fetch(_ variant: FetchVariant, progress: (@Sendable (TransferProgress) -> Void)? = nil) async throws {
        guard let progress else {
            _ = try await runner.runWithoutIndex(variant.arguments)
            return
        }
        let reader = ProgressReader(progress)
        let arguments = [variant.arguments[0], "--progress"] + variant.arguments.dropFirst()
        _ = try await runner.runWithoutIndex(arguments) { reader.append($0) }
    }

    /// Local branch `branch` read afresh, with its upstream and how far the two have moved apart; nil when it does not exist.
    public func branch(_ branch: Ref) async -> Branch? {
        guard let result = try? await runner.run(["for-each-ref", RefsParser.formatArgument, branch.rawValue]) else { return nil }
        return RefsParser.parse(result.stdout, remotes: []).branches.first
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
    public func isValidRemoteName(_ name: Remote) async -> Bool {
        guard !name.name.isEmpty, !name.name.hasPrefix("-") else { return false }
        return (try? await runner.run(["check-ref-format", "refs/remotes/\(name)/test"])) != nil
    }

    /// Adds remote `name` with `url`; nothing is fetched. Fails when the remote exists.
    public func addRemote(_ name: Remote, url: String) async throws {
        _ = try await runner.runWrite(["remote", "add", "--", name.name, url])
    }

    /// Renames remote `name`; its remote-tracking branches and the upstreams of local branches follow.
    public func renameRemote(_ name: Remote, to newName: Remote) async throws {
        _ = try await runner.runWrite(["remote", "rename", "--", name.name, newName.name])
    }

    /// Replaces the fetch and push URL of remote `name`.
    public func setRemoteURL(_ name: Remote, url: String) async throws {
        _ = try await runner.runWrite(["remote", "set-url", "--", name.name, url])
    }

    /// Removes remote `name` with its remote-tracking branches and its configuration; local branches that tracked it lose their upstream.
    public func removeRemote(_ name: Remote) async throws {
        _ = try await runner.runWrite(["remote", "remove", "--", name.name])
    }

    /// Removes remote `name` like `removeRemote` and returns what it removed, so that `UndoStep.remote` can bring it back; without a complete record nothing is removed.
    public func removeRemoteKeepingConfig(_ name: Remote) async throws -> RemovedRemote {
        let removed = RemovedRemote(name: name, entries: try await configEntries(removedWith: name), refs: try await trackingRefs(of: name))
        try await removeRemote(name)
        return removed
    }

    /// True while no remote of that name has been added since it was removed.
    func canRestoreRemote(_ removed: RemovedRemote) async throws -> Bool {
        try await !remotes().contains(removed.name)
    }

    /// Writes the configuration that went with the remote and its remote-tracking branches back, then fetches it to bring them up to date.
    /// A failed fetch, for example offline, leaves the remote as it was at removal; it is not reported.
    func restoreRemote(_ removed: RemovedRemote) async throws {
        guard try await canRestoreRemote(removed) else { throw GitError(arguments: ["remote"], exitCode: 1, stderr: "A remote named \(removed.name) exists again; there is nothing to undo.") }
        for entry in removed.entries {
            _ = try await runner.runWrite(["config", "--add", entry.key, entry.value])
        }
        let direct = removed.refs.filter { $0.symref == nil }.map { "create \($0.ref) \($0.commit)\n" }
        if !direct.isEmpty {
            _ = try await runner.runWrite(["update-ref", "--stdin"], stdin: Data(("start\n" + direct.joined() + "commit\n").utf8))
        }
        for ref in removed.refs {
            if let target = ref.symref { _ = try await runner.runWrite(["symbolic-ref", ref.ref.rawValue, target.rawValue]) }
        }
        _ = try? await fetch(.remote(removed.name, prune: false))
    }

    private func trackingRefs(of remote: Remote) async throws -> [RemoteTrackingBranch] {
        let result = try await runner.run(["for-each-ref", "--format=%(refname)%00%(objectname)%00%(symref)", "refs/remotes/\(remote)/"])
        return result.stdoutString.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { return nil }
            return RemoteTrackingBranch(ref: Ref(parsed: parts[0]), commit: ObjectName(parts[1]), remote: remote, symref: parts[2].isEmpty ? nil : Ref(parsed: parts[2]))
        }
    }

    /// The local configuration `git remote remove` deletes, in file order; multi-valued keys keep every value: the remote's section, the upstreams on it, and where branches push and `remote.pushDefault` when they name it.
    private func configEntries(removedWith remote: Remote) async throws -> [RemovedRemote.Entry] {
        // Exit code 1 means nothing matches.
        let result = try await runner.run(["config", "--local", "-z", "--get-regexp", #"^(remote|branch)\."#], accepting: [0, 1])
        let entries = result.stdoutString.split(separator: "\0").compactMap { record -> RemovedRemote.Entry? in
            let parts = record.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = parts.first else { return nil }
            return RemovedRemote.Entry(key: String(key), value: parts.count > 1 ? String(parts[1]) : "")
        }
        let tracking = Set(entries.filter { $0.section.hasPrefix("branch.") && $0.name == "remote" && $0.value == remote.name }.map(\.section))
        return entries.filter { entry in
            switch entry.name {
            case _ where entry.section == "remote.\(remote)": true
            case "remote", "merge": tracking.contains(entry.section)
            case "pushremote", "pushdefault": entry.value == remote.name
            default: false
            }
        }
    }
}

/// A removed remote's remote-tracking branches and the configuration that went with it, enough to add it back as it was.
public struct RemovedRemote: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        /// As git prints it: section and name in lower case, the subsection as it is.
        public let key: String
        public let value: String

        /// `branch.<name>` of `branch.<name>.remote`; a branch or remote name may contain dots.
        var section: Substring { key[..<(key.lastIndex(of: ".") ?? key.endIndex)] }
        var name: Substring { key[section.endIndex...].dropFirst() }
    }

    public let name: Remote
    public let entries: [Entry]
    public let refs: [RemoteTrackingBranch]
}

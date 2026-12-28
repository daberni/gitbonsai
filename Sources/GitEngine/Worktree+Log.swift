import Foundation
import Synchronization

extension Worktree {
    /// Streams commits in the order git emits them for `options.order`, always children before parents.
    /// A repository without any commits yields an empty stream instead of git's "does not have any commits" error.
    public func log(_ options: LogOptions = LogOptions()) -> AsyncThrowingStream<Commit, Error> {
        let runner = runner
        let repository = self
        return AsyncThrowingStream { continuation in
            let task = Task {
                var parser = LogParser()
                do {
                    let headExists = try await repository.existingCommit(.head) != nil
                    let chunks = runner.stream(options.arguments(includingHead: headExists))
                    for try await chunk in chunks {
                        for commit in parser.feed(chunk) { continuation.yield(commit) }
                    }
                    continuation.finish()
                } catch let error as GitError where error.kind == .unbornBranch {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    public func status(includeUntracked: Bool = true) async throws -> RepositoryStatus {
        let untracked = includeUntracked ? "all" : "no"
        let result = try await runner.runRefreshingIndex(Self.cachedUntrackedAll + ["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=\(untracked)"])
        let status = MergeToolRuns.hidingTemporaryFiles(in: try StatusParser.parse(result.stdout), repositoryPath: path)
        // When git cannot tell, every conflict counts as open.
        guard status.hasConflicts, let resolved = try? await resolvedConflicts(among: status.conflicted), !resolved.isEmpty else { return status }
        return RepositoryStatus(head: status.head, entries: status.entries.map { entry in
            var entry = entry
            entry.isResolved = resolved.contains(entry.path)
            return entry
        })
    }
    /// git uses the untracked cache only when the asked mode matches `status.showUntrackedFiles`; without this, `--untracked-files=all` scans every folder each time.
    static let cachedUntrackedAll = ["-c", "status.showUntrackedFiles=all"]

    /// The IDs of the history in the order the history's `git log` lists them, for the stash commits and worktree HEADs it adds. Cheaper than the log: no message is read.
    public func historyOrder(_ order: HistoryOrder, stashCommits: [ObjectName], worktreeHeads: [ObjectName]) async throws -> [ObjectName] {
        var options = LogOptions()
        options.order = order
        options.stashCommits = stashCommits
        options.worktreeHeads = worktreeHeads
        let headExists = try await existingCommit(.head) != nil
        let result = try await runner.run(options.revListArguments(includingHead: headExists))
        return result.stdoutString.split(separator: "\n").map { ObjectName(String($0)) }
    }
}

/// How the history sorts commits that do not depend on each other; every order lists a commit before its parents.
public enum HistoryOrder: String, Sendable, Hashable, CaseIterable {
    /// Newest commit date first across branches (`--date-order`).
    case date
    /// Newest author date first across branches (`--author-date-order`); differs from `date` after rebases, amends and cherry-picks.
    case authorDate
    /// Each line of development kept together (`--topo-order`).
    case branchesTogether

    var argument: String {
        switch self {
        case .date: "--date-order"
        case .authorDate: "--author-date-order"
        case .branchesTogether: "--topo-order"
        }
    }
}

public struct LogOptions: Sendable, Hashable {
    /// The history is branches, remote branches, tags, this worktree's HEAD and the detached HEADs of the other worktrees.
    /// Other namespaces stay out: tools keep snapshots and backups under their own refs (`refs/codex/…`).
    public var limit: Int? = nil
    public var order: HistoryOrder = .date
    /// Stash commits shown as rows of their own; the stash ref alone would only reach the newest.
    public var stashCommits: [ObjectName] = []
    /// Detached HEADs of other worktrees: no ref names them, so the log would miss commits only they reach.
    public var worktreeHeads: [ObjectName] = []

    public init() {}

    /// The detached HEADs among `worktrees`, sorted and without repeats; this worktree's own may be among them, since HEAD is named anyway.
    public static func detachedHeads(of worktrees: [Worktree]) -> [ObjectName] {
        let heads = worktrees.compactMap { worktree -> ObjectName? in
            guard !worktree.isPrunable, case .detached(let commit)? = worktree.head else { return nil }
            return commit
        }
        return Set(heads).sorted()
    }

    private static let historyRefs = ["--branches", "--remotes", "--tags"]

    /// An unborn HEAD (no commit yet) would make git fail, so it is only named when it exists.
    func arguments(includingHead: Bool) -> [String] {
        ["log", LogFormat.formatArgument] + selection(includingHead: includingHead)
    }

    /// The same commits in the same order, as bare IDs from `git rev-list`.
    fileprivate func revListArguments(includingHead: Bool) -> [String] {
        ["rev-list"] + selection(includingHead: includingHead)
    }

    /// `--ignore-missing` skips a stash commit dropped since the refs were read; `--` keeps a file named like a revision, such as `HEAD`, from being taken for a path.
    private func selection(includingHead: Bool) -> [String] {
        var args = [order.argument, "--ignore-missing"] + Self.historyRefs + (includingHead ? ["HEAD"] : [])
        if let limit { args.append("-n\(limit)") }
        args.append(contentsOf: stashCommits.map(\.rawValue))
        args.append(contentsOf: worktreeHeads.map(\.rawValue))
        args.append("--")
        return args
    }
}

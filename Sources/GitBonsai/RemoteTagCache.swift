import Foundation
import GitEngine

/// The tags each remote has, asked once with `git ls-remote --tags` and kept until something may have changed them: a fetch, pull or push through this repository
/// (whatever started it, an automatic fetch or a tag action included), another worktree, other remotes, or a remote URL changed outside the app.
/// While a remote is asked again its last answer stays, so the marks change only once the new answer is in.
@MainActor
final class RemoteTagCache {
    enum Lookup {
        case loaded([Ref: TagTarget])
        case failed(GitError?)
    }

    /// Called when a lookup finished.
    var onChange: (() -> Void)?
    /// The latest answer of each remote, kept while it is asked again.
    private(set) var lookups: [RemoteName: Lookup] = [:]
    /// The remotes being asked right now.
    private(set) var pending: Set<RemoteName> = []
    private var repository: Repository?
    /// The URL each remote had when it was asked; a remote that now points elsewhere is asked again.
    private var urls: [RemoteName: String] = [:]
    private var startedAt: Date?
    /// Answers of lookups started before the last round are dropped.
    private var generation = 0

    /// Asks every remote whose answer is missing or stale. Returns at once; answers arrive through `onChange`.
    func refresh(repository: Repository, remotes: [RemoteName]) async {
        let stale = await isStale(repository: repository, remotes: remotes)
        let current = Dictionary(((try? await repository.remotes()) ?? []).compactMap { remote in remote.url.map { (remote.name, $0) } }) { first, _ in first }
        let moved = urls.contains { name, url in current[name].map { $0 != url } ?? false }
        if self.repository !== repository || moved || !Set(lookups.keys).union(pending).isSubset(of: remotes) { reset() }
        self.repository = repository
        urls = current
        let due = remotes.filter { stale || (lookups[$0] == nil && !pending.contains($0)) }
        guard !due.isEmpty else { return }
        if stale {
            generation += 1
            pending = []
        }
        if stale || startedAt == nil { startedAt = Date() }
        let round = generation
        for remote in due {
            pending.insert(remote)
            Task {
                let lookup: Lookup
                do {
                    lookup = .loaded(try await repository.remoteTags(on: remote))
                } catch {
                    lookup = .failed(error as? GitError)
                }
                guard round == generation else { return }
                lookups[remote] = lookup
                pending.remove(remote)
                onChange?()
            }
        }
    }

    /// Forgets every answer, for another repository or a changed set of remotes.
    func reset() {
        generation += 1
        lookups = [:]
        pending = []
        startedAt = nil
    }

    /// How each answered remote compares with `local`, in the order of `remotes`.
    func states(for remotes: [RemoteName], local: [Ref: TagTarget]) -> [(remote: RemoteName, states: [Ref: TagSyncState])] {
        remotes.compactMap { remote in
            guard case .loaded(let tags)? = lookups[remote] else { return nil }
            return (remote, Repository.compareTags(local: local, remote: tags))
        }
    }

    /// A quiet line for the list: still asking, or which remotes did not answer. Nil when every remote answered.
    func note(for remotes: [RemoteName]) -> String? {
        if remotes.isEmpty { return String(localized: "tag.remoteStatus.noRemote", defaultValue: "No remote to compare with", bundle: .module) }
        if !pending.isDisjoint(with: remotes) { return String(localized: "tag.remoteStatus.comparing", defaultValue: "Comparing with remote…", bundle: .module) }
        let failed = remotes.compactMap { remote -> (RemoteName, GitError?)? in
            guard case .failed(let error)? = lookups[remote] else { return nil }
            return (remote, error)
        }
        guard let (remote, error) = failed.first else { return nil }
        guard failed.count == 1 else { return String(localized: "tag.remoteStatus.unreachableCount", defaultValue: "\(failed.count) remotes not reachable", bundle: .module) }
        if error?.kind == .timedOut { return String(localized: "tag.remoteStatus.timeout", defaultValue: "\(remote.rawValue) does not answer", bundle: .module) }
        return String(localized: "tag.remoteStatus.unreachable", defaultValue: "\(remote.rawValue) not reachable", bundle: .module)
    }

    private func isStale(repository: Repository, remotes: [RemoteName]) async -> Bool {
        guard let cached = self.repository, cached === repository, let startedAt else { return false }
        let log = await repository.commandLog
        return log.contains { entry in
            entry.startedAt.addingTimeInterval(entry.result.duration) >= startedAt && Self.mayChangeRemoteTags(entry.result.arguments)
        }
    }

    /// `git fetch`, `pull` and `push` in any form, behind leading `-c` options; `git stash push` is not one of them.
    nonisolated static func mayChangeRemoteTags(_ arguments: [String]) -> Bool {
        var rest = arguments[...]
        while rest.first == "-c" { rest = rest.dropFirst(2) }
        return ["fetch", "pull", "push"].contains(rest.first ?? "")
    }
}

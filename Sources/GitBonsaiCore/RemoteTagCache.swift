import Foundation
import GitEngine

/// The tags each remote has, asked once with `git ls-remote --tags` and kept until something may have changed them: a fetch, pull or push through this repository
/// (whatever started it, an automatic fetch or a tag action included), another worktree, other remotes, or a remote URL changed outside the app.
/// While a remote is asked again its last answer stays, so the marks change only once the new answer is in.
@MainActor
package final class RemoteTagCache {
    private enum Lookup {
        case loaded([Ref: RemoteTag])
        case failed(GitError?)
    }

    /// Called when a lookup finished.
    var onChange: (() -> Void)?
    /// The latest answer of each remote, kept while it is asked again.
    private var lookups: [Remote: Lookup] = [:]
    /// The remotes being asked right now.
    private var pending: Set<Remote> = []
    private let repository: Repository
    /// The URL each remote had when it was asked; a remote that now points elsewhere is asked again.
    private var urls: [Remote: String] = [:]
    private var startedAt: Date?
    /// Answers of lookups started before the last round are dropped.
    private var generation = 0

    init(repository: Repository) {
        self.repository = repository
    }

    /// Asks remotes whose answer is missing or stale. Answers arrive through `onChange`.
    func refresh(remotes: [Remote], commandLog: [GitCommandLogEntry]) {
        let stale = isStale(commandLog)
        let current = Dictionary(remotes.compactMap { remote in remote.url.map { (remote, $0) } }) { first, _ in first }
        let moved = remotes.contains { remote in (lookups[remote] != nil || pending.contains(remote)) && urls[remote] != remote.url }
        if moved || !Set(lookups.keys).union(pending).isSubset(of: remotes) { reset() }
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

    /// Forgets every answer, for a changed set of remotes.
    private func reset() {
        generation += 1
        lookups = [:]
        pending = []
        startedAt = nil
    }

    /// How every tag compares with each remote that answered, in the order of `remotes`.
    package func states(for remotes: [Remote], local: [Tag], otherLocal: [Ref: ObjectName]) -> [(remote: Remote, states: [Ref: TagSyncState])] {
        remotes.compactMap { remote in
            answer(of: remote).map { (remote, Repository.compareTags(local: local, otherLocal: otherLocal, remote: $0)) }
        }
    }

    /// How one tag stands on every one of `remotes`; nil where the remote has not answered or neither side has the tag.
    func states(of name: Ref, local: Tag?, otherLocal: ObjectName?, on remotes: [Remote]) -> TagRules.States {
        remotes.map { remote in
            (remote, answer(of: remote).flatMap { Repository.compareTag(local: local, otherLocal: otherLocal, remote: $0[name]) })
        }
    }

    /// The tags the remote answered with, unless it points elsewhere by now.
    private func answer(of remote: Remote) -> [Ref: RemoteTag]? {
        guard urls[remote] == remote.url, case .loaded(let tags)? = lookups[remote] else { return nil }
        return tags
    }

    /// One of `remotes` was asked for its tags and has not answered yet.
    package func isAsking(_ remotes: [Remote]) -> Bool {
        remotes.contains { urls[$0] == $0.url && pending.contains($0) }
    }

    /// The remotes whose last lookup failed, in the order of `remotes`.
    package func failures(for remotes: [Remote]) -> [(remote: Remote, error: GitError?)] {
        remotes.compactMap { remote in
            guard urls[remote] == remote.url, case .failed(let error)? = lookups[remote] else { return nil }
            return (remote, error)
        }
    }

    private func isStale(_ commandLog: [GitCommandLogEntry]) -> Bool {
        guard let startedAt else { return false }
        return commandLog.contains { entry in
            entry.startedAt.addingTimeInterval(entry.result.duration) >= startedAt && Self.mayChangeRemoteTags(entry.result.arguments)
        }
    }

    /// `git fetch`, `pull` and `push` in any form, behind leading `-c` options; `git stash push` is not one of them.
    private nonisolated static func mayChangeRemoteTags(_ arguments: [String]) -> Bool {
        var rest = arguments[...]
        while rest.first == "-c" { rest = rest.dropFirst(2) }
        return ["fetch", "pull", "push"].contains(rest.first ?? "")
    }
}

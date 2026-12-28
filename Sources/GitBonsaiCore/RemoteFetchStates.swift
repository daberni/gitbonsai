import Foundation
import GitEngine

/// How each remote of a tab stands after the fetches so far: when it was last fetched, whether one is running, and why the last one failed.
@MainActor
package final class RemoteFetchStates {
    package struct State: Sendable, Equatable {
        package var lastFetched: Date?
        package var isRunning = false
        /// git's message when the last fetch of this remote failed; nil once one succeeds.
        package var failure: String?

        package init(lastFetched: Date? = nil, isRunning: Bool = false, failure: String? = nil) {
            self.lastFetched = lastFetched
            self.isRunning = isRunning
            self.failure = failure
        }
    }

    private var states: [Remote: State] = [:]
    package var onChange: (() -> Void)?

    package init() {}

    package subscript(remote: Remote) -> State { states[remote] ?? State() }

    /// The remotes a fetch reaches: one for a variant that names it, otherwise every configured one.
    package static func remotes(of variant: FetchVariant, configured: [Remote]) -> [Remote] {
        switch variant {
        case .allRemotes, .tags: configured
        case .remote(let remote, _), .tag(_, let remote): [remote]
        }
    }

    func began(_ remotes: [Remote]) {
        for remote in remotes { states[remote, default: State()].isRunning = true }
        onChange?()
    }

    /// `failure` is git's message for the whole fetch; with several remotes only those git names as failed get it, the others count as fetched.
    func finished(_ remotes: [Remote], at date: Date, failure: String?) {
        let failed = failure.map { Self.failedRemotes(in: $0, of: remotes) } ?? []
        for remote in remotes {
            var state = states[remote, default: State()]
            state.isRunning = false
            if failed.contains(remote) {
                state.failure = failure
            } else {
                state.failure = nil
                state.lastFetched = date
            }
            states[remote] = state
        }
        onChange?()
    }

    func cancelled(_ remotes: [Remote]) {
        for remote in remotes { states[remote]?.isRunning = false }
        onChange?()
    }

    /// The last fetch time per remote from FETCH_HEAD, for remotes this tab has not fetched itself; a newer time of the tab's own wins.
    func seed(_ times: [Remote: Date]) {
        var changed = false
        for (remote, date) in times where (states[remote]?.lastFetched ?? .distantPast) < date {
            states[remote, default: State()].lastFetched = date
            changed = true
        }
        if changed { onChange?() }
    }

    /// `git fetch --all` reports each remote it could not fetch as "error: could not fetch <remote>"; a single remote's failure names none, so all of `remotes` failed.
    private static func failedRemotes(in message: String, of remotes: [Remote]) -> Set<Remote> {
        guard remotes.count > 1 else { return Set(remotes) }
        let named = Set(message.split(separator: "\n").compactMap { line -> String? in
            guard let range = line.range(of: "could not fetch ") else { return nil }
            return line[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "'\" "))
        })
        let failed = Set(remotes.filter { named.contains($0.name) })
        // A failure that names no remote, such as a lock that is held, hit them all.
        return failed.isEmpty ? Set(remotes) : failed
    }
}

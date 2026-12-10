import Foundation
import GitBonsaiCore
import GitEngine

/// What the Tags list says quietly about the comparison with the remotes, when not every remote answered.
enum RemoteTagNote: Equatable {
    case noRemote
    case comparing
    case timedOut(Remote)
    case notReachable(Remote)
    case unreachable(count: Int)

    /// Nil when every remote answered.
    @MainActor
    init?(_ cache: RemoteTagCache, remotes: [Remote]) {
        let failed = cache.failures(for: remotes)
        if remotes.isEmpty {
            self = .noRemote
        } else if cache.isAsking(remotes) {
            self = .comparing
        } else if failed.count > 1 {
            self = .unreachable(count: failed.count)
        } else if let (remote, error) = failed.first {
            self = error?.kind == .timedOut ? .timedOut(remote) : .notReachable(remote)
        } else {
            return nil
        }
    }

    var text: String {
        switch self {
        case .noRemote: String(localized: "tag.remoteStatus.noRemote", defaultValue: "No remote to compare with", bundle: .module)
        case .comparing: String(localized: "tag.remoteStatus.comparing", defaultValue: "Comparing with remote…", bundle: .module)
        case .timedOut(let remote): String(localized: "tag.remoteStatus.timeout", defaultValue: "\(remote.name) does not answer", bundle: .module)
        case .notReachable(let remote): String(localized: "tag.remoteStatus.unreachable", defaultValue: "\(remote.name) not reachable", bundle: .module)
        case .unreachable(let count): String(localized: "tag.remoteStatus.unreachableCount", defaultValue: "\(count) remotes not reachable", bundle: .module)
        }
    }
}

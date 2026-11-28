import Foundation

/// A branch: a head under `refs/heads/` with the commit at its tip and the upstream it pulls from.
public struct Branch: Sendable, Hashable, Identifiable {
    public var id: Ref { ref }
    public let ref: Ref
    public let commit: ObjectName
    /// Usually a remote-tracking branch.
    public let upstream: Ref?
    /// Commits on the branch that its upstream lacks, and the other way round; nil without an upstream or when it is gone.
    public let ahead: Int?
    public let behind: Int?

    public init(ref: Ref, commit: ObjectName, upstream: Ref? = nil, ahead: Int? = nil, behind: Int? = nil) {
        self.ref = ref
        self.commit = commit
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
    }

    /// The name without `refs/heads/`.
    public var name: String { ref.shortName }
}

/// A remote-tracking branch: the repository's copy of a remote's branch under `refs/remotes/<remote>/`, which fetch and push move.
public struct RemoteTrackingBranch: Sendable, Hashable, Identifiable {
    public var id: Ref { ref }
    public let ref: Ref
    public let commit: ObjectName
    public let remote: RemoteName

    public init(ref: Ref, commit: ObjectName, remote: RemoteName) {
        self.ref = ref
        self.commit = commit
        self.remote = remote
    }

    /// `origin/main`.
    public var name: String { ref.shortName }

    /// The branch as its remote names it, `refs/heads/main` for `refs/remotes/origin/main`.
    public var branchOnRemote: Ref { ref.branchOnRemote ?? ref }
}

/// The branches, remote-tracking branches and tags of a repository, read together.
public struct RefListing: Sendable, Hashable {
    public var branches: [Branch]
    public var remoteTrackingBranches: [RemoteTrackingBranch]
    public var tags: [Tag]

    public init(branches: [Branch] = [], remoteTrackingBranches: [RemoteTrackingBranch] = [], tags: [Tag] = []) {
        self.branches = branches
        self.remoteTrackingBranches = remoteTrackingBranches
        self.tags = tags
    }

    /// Every ref with the commit it points to, tags peeled: branches first, then remote-tracking branches, then tags.
    public var commits: [(ref: Ref, commit: ObjectName)] {
        branches.map { ($0.ref, $0.commit) } + remoteTrackingBranches.map { ($0.ref, $0.commit) } + tags.map { ($0.ref, $0.commitID) }
    }

    public var refs: [Ref] { commits.map(\.ref) }

    public func branch(_ ref: Ref) -> Branch? { branches.first { $0.ref == ref } }
    public func remoteTrackingBranch(_ ref: Ref) -> RemoteTrackingBranch? { remoteTrackingBranches.first { $0.ref == ref } }
    public func tag(_ ref: Ref) -> Tag? { tags.first { $0.ref == ref } }

    /// The commit `ref` points to, nil when it is none of the listed refs.
    public func commit(of ref: Ref) -> ObjectName? { commits.first { $0.ref == ref }?.commit }

    /// The refs that point to each commit, in listing order.
    public var refsByCommit: [ObjectName: [Ref]] {
        var result: [ObjectName: [Ref]] = [:]
        for (ref, commit) in commits { result[commit, default: []].append(ref) }
        return result
    }
}

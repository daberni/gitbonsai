import Foundation

/// The branches, remote-tracking branches and tags of a repository, read together.
public struct RefListing: Sendable, Hashable {
    public var branches: [Branch]
    public var remoteTrackingBranches: [RemoteTrackingBranch]
    /// The tags of commits.
    public var tags: [Tag]
    /// The commit each ref points to with its date and subject, tags peeled, as a ref picker shows it.
    public var commitSummaries: [Ref: CommitSummary]
    /// Tags of a tree or a blob with the object their ref names. They have no place in the history; only a comparison with a remote's tags needs them, so that one is not taken for a tag only the remote has.
    public var otherTags: [Ref: ObjectName]

    public init(branches: [Branch] = [], remoteTrackingBranches: [RemoteTrackingBranch] = [], tags: [Tag] = [], commitSummaries: [Ref: CommitSummary] = [:], otherTags: [Ref: ObjectName] = [:]) {
        self.branches = branches
        self.remoteTrackingBranches = remoteTrackingBranches
        self.tags = tags
        self.commitSummaries = commitSummaries
        self.otherTags = otherTags
    }

    /// Every ref with the commit it points to, tags peeled: branches first, then remote-tracking branches, then tags.
    public var commits: [(ref: Ref, commit: ObjectName)] {
        branches.map { ($0.ref, $0.commit) } + remoteTrackingBranches.map { ($0.ref, $0.commit) } + tags.map { ($0.ref, $0.commit) }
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

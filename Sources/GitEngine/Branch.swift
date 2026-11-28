import Foundation

/// A branch: a head under `refs/heads/` with the commit at its tip and the upstream it pulls from.
public struct Branch: Sendable, Hashable, Identifiable {
    public var id: Ref { ref }
    public let ref: Ref
    public let commit: ObjectName
    /// Where it pulls from; nil without an upstream on a remote.
    public let upstream: Upstream?
    /// Commits on the branch that its upstream lacks, and the other way round; nil without an upstream or when it is gone.
    public let ahead: Int?
    public let behind: Int?

    public init(ref: Ref, commit: ObjectName, upstream: Upstream? = nil, ahead: Int? = nil, behind: Int? = nil) {
        self.ref = ref
        self.commit = commit
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
    }

    /// The name without `refs/heads/`.
    public var name: String { ref.shortName }
}

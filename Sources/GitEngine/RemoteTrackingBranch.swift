import Foundation

/// A remote-tracking branch: the repository's copy of a remote's branch under `refs/remotes/<remote>/`, which fetch and push move.
public struct RemoteTrackingBranch: Sendable, Hashable, Identifiable {
    public var id: Ref { ref }
    public let ref: Ref
    public let commit: ObjectName
    public let remote: Remote
    /// The ref a symbolic one names, such as `refs/remotes/origin/main` for `refs/remotes/origin/HEAD`; nil for a plain one.
    public let symref: Ref?

    public init(ref: Ref, commit: ObjectName, remote: Remote, symref: Ref? = nil) {
        self.ref = ref
        self.commit = commit
        self.remote = remote
        self.symref = symref
    }

    /// `origin/main`.
    public var name: String { ref.shortName }

    /// The branch as its remote names it, `refs/heads/main` for `refs/remotes/origin/main`.
    public var branchOnRemote: Ref { ref.branch(on: remote) ?? ref }
}

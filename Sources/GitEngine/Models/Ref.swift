import Foundation

public enum RefKind: Sendable, Hashable {
    case localBranch
    case remoteBranch(remote: RemoteName)
    case tag
    case stash
    case other
}

/// A ref as read from `git for-each-ref`. `name` is the short name (`main`, `origin/main`, `v1.0`), `fullName` the full ref (`refs/heads/main`).
public struct Ref: Sendable, Hashable, Identifiable {
    public var id: RefName { fullName }
    public let fullName: RefName
    public let name: String
    public let kind: RefKind
    /// SHA of the commit the ref points to (peeled for annotated tags).
    public let target: ObjectName
    public let isHead: Bool
    /// The branch it pulls from, usually a remote-tracking branch.
    public let upstream: RefName?
    public let ahead: Int?
    public let behind: Int?

    public init(fullName: RefName, name: String, kind: RefKind, target: ObjectName, isHead: Bool, upstream: RefName?, ahead: Int?, behind: Int?) {
        self.fullName = fullName
        self.name = name
        self.kind = kind
        self.target = target
        self.isHead = isHead
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
    }

    /// For a remote-tracking branch, the branch as its remote names it (`refs/heads/…`); nil for every other ref.
    public var branchOnRemote: RefName? {
        guard case .remoteBranch(let remote) = kind else { return nil }
        return .localBranch(String(name.dropFirst(remote.rawValue.count + 1)))
    }
}

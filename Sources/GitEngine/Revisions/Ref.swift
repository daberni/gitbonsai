import Foundation

/// A ref by its full name (`refs/heads/main`, `refs/remotes/origin/main`, `refs/tags/v1`), in gitglossary(7) words a ref: a name that begins with `refs/`.
public struct Ref: RawRepresentable, Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    /// Where the ref lives, by its namespace.
    public enum Kind: Sendable, Hashable {
        /// A head under `refs/heads/`.
        case branch
        /// The repository's copy of a remote's branch under `refs/remotes/`.
        case remoteTrackingBranch
        case tag
        /// Any other namespace, such as `refs/stash` or `refs/notes/…`.
        case other
    }

    public let rawValue: String

    /// Nil for anything but a full name under `refs/`; a short name such as `main` names no ref by itself.
    public init?(rawValue: String) {
        guard rawValue.hasPrefix("refs/") else { return nil }
        self.rawValue = rawValue
    }

    public init?(_ fullName: String) {
        self.init(rawValue: fullName)
    }

    /// A full name git printed, such as `%(refname)` or `branch refs/heads/…` in `worktree list`.
    init(parsed fullName: String) {
        rawValue = fullName
    }

    public static func localBranch(_ name: String) -> Ref { Ref(parsed: "refs/heads/\(name)") }
    public static func remoteBranch(_ branch: String, on remote: RemoteName) -> Ref { Ref(parsed: "refs/remotes/\(remote)/\(branch)") }
    public static func tag(_ name: String) -> Ref { Ref(parsed: "refs/tags/\(name)") }

    public var kind: Kind {
        if rawValue.hasPrefix("refs/heads/") { return .branch }
        if rawValue.hasPrefix("refs/remotes/") { return .remoteTrackingBranch }
        if rawValue.hasPrefix("refs/tags/") { return .tag }
        return .other
    }

    /// The branch name of a branch (`main` for `refs/heads/main`), nil for any other ref.
    public var branchName: String? { strip("refs/heads/") }

    /// The name of a tag (`v1` for `refs/tags/v1`), nil for any other ref.
    public var tagName: String? { strip("refs/tags/") }

    /// The name git shows for the ref: `main`, `origin/main`, `v1`; other refs keep their full name.
    public var shortName: String { strip("refs/heads/") ?? strip("refs/remotes/") ?? strip("refs/tags/") ?? rawValue }

    /// For a remote-tracking branch of `remote`, the branch as the remote names it (`refs/heads/main` for `refs/remotes/origin/main`); nil when the ref is no branch of that remote.
    public func branch(on remote: RemoteName) -> Ref? {
        strip("refs/remotes/\(remote)/").map { .localBranch($0) }
    }

    private func strip(_ prefix: String) -> String? {
        rawValue.hasPrefix(prefix) ? String(rawValue.dropFirst(prefix.count)) : nil
    }

    public var description: String { rawValue }

    public static func < (lhs: Ref, rhs: Ref) -> Bool { lhs.rawValue < rhs.rawValue }
}

extension Ref {
    /// The ref as a revision, for an operation that also accepts objects and expressions.
    public var revision: Revision { Revision(rawValue: rawValue) }
}

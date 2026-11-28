import Foundation

/// The full name of an object, in gitglossary(7) words its object name: 40 hex characters, 64 in a SHA-256 repository.
/// A type of its own, so that an object name, a ref name and a revision expression cannot stand in for each other.
public struct ObjectID: RawRepresentable, Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    /// Takes git's output as it is; git only prints full object names where the engine reads them.
    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// The abbreviation the app shows; git's own `--abbrev` may differ.
    public var short: String { String(rawValue.prefix(7)) }

    public var description: String { rawValue }

    public static func < (lhs: ObjectID, rhs: ObjectID) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A ref by its full name (`refs/heads/main`, `refs/remotes/origin/main`, `refs/tags/v1`, `refs/stash`), in gitglossary(7) words a refname.
public struct RefName: RawRepresentable, Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public static func localBranch(_ name: String) -> RefName { RefName("refs/heads/\(name)") }
    public static func remoteBranch(_ name: String) -> RefName { RefName("refs/remotes/\(name)") }
    public static func tag(_ name: String) -> RefName { RefName("refs/tags/\(name)") }

    /// The branch name of a local branch (`main` for `refs/heads/main`), nil for any other ref.
    public var branchName: String? { strip("refs/heads/") }

    /// The name git shows for the ref: `main`, `origin/main`, `v1`; other refs keep their full name.
    public var shortName: String { strip("refs/heads/") ?? strip("refs/remotes/") ?? strip("refs/tags/") ?? rawValue }

    private func strip(_ prefix: String) -> String? {
        rawValue.hasPrefix(prefix) ? String(rawValue.dropFirst(prefix.count)) : nil
    }

    public var description: String { rawValue }

    public static func < (lhs: RefName, rhs: RefName) -> Bool { lhs.rawValue < rhs.rawValue }
}

extension ObjectID {
    /// The object as a revision, for an operation that also accepts refs and expressions.
    public var revision: Revision { Revision(rawValue: rawValue) }
}

extension RefName {
    /// The ref as a revision, for an operation that also accepts objects and expressions.
    public var revision: Revision { Revision(rawValue: rawValue) }
}

/// What git resolves to an object (gitrevisions(7)): an object name, a ref name or an expression such as `HEAD~2`, `main@{upstream}` or `a^{commit}`.
/// Engine operations that accept any of them take a revision; the app passes an object or a ref it read and only builds expressions where the user typed one.
public struct Revision: RawRepresentable, Hashable, Sendable, CustomStringConvertible, ExpressibleByStringInterpolation {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// Literals are expressions written into the code, such as `HEAD` or `"\(branch)@{upstream}"`.
    public init(stringLiteral value: String) {
        rawValue = value
    }

    public static let head: Revision = "HEAD"

    public var description: String { rawValue }
}

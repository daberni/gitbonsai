import Foundation

/// A remote: a name in the repository's configuration, with its fetch URL when it was read from there.
/// git identifies a remote by its name, so two values of the same name are the same remote, whether or not one of them knows the URL.
public struct Remote: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let name: String
    /// The fetch URL; nil when only the name is known, such as from `branch.<name>.remote`, or for a remote configured without one.
    public let url: String?

    public init(_ name: String, url: String? = nil) {
        self.name = name
        self.url = url
    }

    public static func == (lhs: Remote, rhs: Remote) -> Bool { lhs.name == rhs.name }
    public func hash(into hasher: inout Hasher) { hasher.combine(name) }
    public static func < (lhs: Remote, rhs: Remote) -> Bool { lhs.name < rhs.name }

    /// The name, as git commands and ref names take it.
    public var description: String { name }
}

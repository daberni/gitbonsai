import Foundation

/// The full name of an object, in gitglossary(7) words its object name: 40 hex characters, 64 in a SHA-256 repository.
/// A type of its own, so that an object name, a ref name and a revision expression cannot stand in for each other.
public struct ObjectName: RawRepresentable, Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    /// Takes git's output as it is; git only prints full object names where the engine reads them.
    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// The abbreviation the app shows; git's own `--abbrev` may differ.
    public static let shortLength = 7

    public var short: String { String(rawValue.prefix(Self.shortLength)) }

    public var description: String { rawValue }

    public static func < (lhs: ObjectName, rhs: ObjectName) -> Bool { lhs.rawValue < rhs.rawValue }

    /// The object as a revision, for an operation that also accepts refs and expressions.
    public var revision: Revision { Revision(rawValue: rawValue) }
}

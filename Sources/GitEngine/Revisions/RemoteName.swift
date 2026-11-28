import Foundation

/// The name of a configured remote, such as `origin`.
public struct RemoteName: RawRepresentable, Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }

    public static func < (lhs: RemoteName, rhs: RemoteName) -> Bool { lhs.rawValue < rhs.rawValue }
}

import Foundation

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

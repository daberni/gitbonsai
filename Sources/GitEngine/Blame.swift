import Foundation

/// Which version of a file is blamed.
public enum BlameTarget: Sendable, Hashable {
    case commit(ObjectName)
    case workingTree
}

/// Every line of one version of a file with the commit that last changed it.
public struct Blame: Sendable, Hashable {
    public struct Line: Sendable, Hashable {
        /// The line without its line ending, as in `DiffLine`.
        public let text: String
        /// The line ended with CR LF.
        public let carriageReturn: Bool
        /// Its line number in the version its origin's commit made.
        public let originalNumber: Int
        /// Its index in `origins`.
        public let origin: Int
    }

    /// Where lines come from: a commit and the file's path in it.
    public struct Origin: Sendable, Hashable {
        /// Nil for lines that are not committed yet; author and subject are then git's placeholders.
        public let commit: ObjectName?
        public let authorName: String
        public let authorEmail: String
        public let authorDate: Date
        public let subject: String
        public let path: String
        /// The file as it was before the commit; nil when the commit created it.
        public let previous: Version?
    }

    /// A file at a commit.
    public struct Version: Sendable, Hashable {
        public let commit: ObjectName
        public let path: String

        public init(commit: ObjectName, path: String) {
            self.commit = commit
            self.path = path
        }
    }

    public let lines: [Line]
    public let origins: [Origin]
}

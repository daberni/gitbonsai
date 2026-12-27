import Foundation

/// A commit that changed a file, with what it did to it.
public struct FileRevision: Sendable, Hashable, Identifiable {
    public var id: ObjectName { commit.id }
    public let commit: Commit
    /// The file as this commit left it: its path at that time, and the one before when the commit renamed it.
    public let file: ChangedFile

    public init(commit: Commit, file: ChangedFile) {
        self.commit = commit
        self.file = file
    }
}

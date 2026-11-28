import Foundation

/// A commit in one line, as a ref picker or the conflict view lists it: its object name, when it was committed, who wrote it and its subject.
public struct CommitSummary: Sendable, Hashable {
    public let id: ObjectName
    public let date: Date
    /// Empty where git was not asked for it.
    public let author: String
    public let subject: String

    public init(id: ObjectName, date: Date, author: String = "", subject: String) {
        self.id = id
        self.date = date
        self.author = author
        self.subject = subject
    }

    public var shortID: String { id.short }
}

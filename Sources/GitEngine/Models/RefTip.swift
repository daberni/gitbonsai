import Foundation

/// A commit as a ref picker shows it: its SHA, when it was committed and its subject.
public struct CommitSummary: Sendable, Hashable {
    public let sha: ObjectName
    public let date: Date
    public let subject: String

    public init(sha: ObjectName, date: Date, subject: String) {
        self.sha = sha
        self.date = date
        self.subject = subject
    }

    public var shortID: String { sha.short }
}

/// A branch, remote-tracking branch or tag with the commit it points to, as a ref picker shows it. Annotated tags are peeled to their commit.
public struct RefTip: Sendable, Hashable, Identifiable {
    public var id: Ref { ref }
    public let ref: Ref
    public let commit: CommitSummary

    public init(ref: Ref, commit: CommitSummary) {
        self.ref = ref
        self.commit = commit
    }

    /// The short name git accepts as a revision: `main`, `origin/main`, `v1.0`.
    public var name: String { ref.shortName }
}

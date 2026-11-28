import Foundation

/// A tag of a commit in this repository: a ref under `refs/tags/` and what it points at.
public struct Tag: Sendable, Hashable, Identifiable {
    public var id: Ref { ref }
    public let ref: Ref
    /// Short name without `refs/tags/`.
    public var name: String { ref.shortName }
    /// What the ref names: the tag object of an annotated tag, otherwise the tagged object itself.
    public let object: ObjectName
    /// The commit the tag points to, peeled through an annotated tag object.
    public let commit: ObjectName
    /// Annotated tags are objects of their own with tagger, date and message; lightweight tags are only a ref.
    public let isAnnotated: Bool
    /// Tagger date of an annotated tag, committer date of the commit for a lightweight one.
    public let date: Date
    /// First line of the tag message, or of the commit message for a lightweight tag.
    public let subject: String

    public init(ref: Ref, object: ObjectName, commit: ObjectName, isAnnotated: Bool, date: Date, subject: String) {
        self.ref = ref
        self.object = object
        self.commit = commit
        self.isAnnotated = isAnnotated
        self.date = date
        self.subject = subject
    }
}

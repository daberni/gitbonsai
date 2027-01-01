import Foundation

/// One commit as read from `git log`. `id` and `parents` are full SHAs: 40 hex characters, 64 in a SHA-256 repository.
public struct Commit: Sendable, Hashable, Identifiable {
    public let id: ObjectName
    public let parents: [ObjectName]
    public let authorName: String
    public let authorEmail: String
    public let authorDate: Date
    public let committerName: String
    public let committerEmail: String
    public let committerDate: Date
    /// The whole message (`%B`), see `message(from:)`.
    public let message: String
    /// The trailers of the message, such as co-authors and sign-offs; they are still part of `message`.
    public let trailers: [CommitTrailer]

    public init(
        id: ObjectName,
        parents: [ObjectName],
        authorName: String,
        authorEmail: String,
        authorDate: Date,
        committerName: String,
        committerEmail: String,
        committerDate: Date,
        message: String,
        trailers: [CommitTrailer] = []
    ) {
        self.id = id
        self.parents = parents
        self.authorName = authorName
        self.authorEmail = authorEmail
        self.authorDate = authorDate
        self.committerName = committerName
        self.committerEmail = committerEmail
        self.committerDate = committerDate
        self.message = message
        self.trailers = trailers
    }

    /// A message git printed, without surrounding blank lines and with every line ended by a line feed: tools on Windows write CR LF, which Swift takes for one character other than "\n".
    static func message(from printed: String) -> String {
        let trimmed = printed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.utf8.contains(UInt8(ascii: "\r")) ? trimmed.replacingOccurrences(of: "\r\n", with: "\n") : trimmed
    }

    // A SHA names exactly one content, so it alone decides equality; hashing the message would cost as much as the message is long, for every file of a commit in a set or dictionary.
    public static func == (lhs: Commit, rhs: Commit) -> Bool { lhs.id == rhs.id }

    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// The first paragraph of `message` on one line, as git's `%s` prints it: git ends the subject at the first blank line and joins its lines with spaces.
    public var subject: String {
        let paragraph = message[..<(Self.endOfSubject(in: message) ?? message.endIndex)]
        guard paragraph.contains("\n") else { return String(paragraph) }
        return paragraph.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
    }

    /// What follows the subject's paragraph, as git's `%b` prints it.
    public var body: String {
        guard var start = Self.endOfSubject(in: message) else { return "" }
        // Blank lines between subject and body go; the indentation of the body's first line stays.
        while start < message.endIndex {
            let lineEnd = message[start...].firstIndex(of: "\n") ?? message.endIndex
            guard message[start..<lineEnd].allSatisfy(Self.isBlank) else { break }
            start = lineEnd == message.endIndex ? lineEnd : message.index(after: lineEnd)
        }
        return String(message[start...])
    }

    public var coAuthors: [CommitTrailer] { trailers.filter(\.isCoAuthor) }

    public var isMerge: Bool { parents.count > 1 }
    public var shortID: String { id.short }

    private static func isBlank(_ character: Character) -> Bool { character == " " || character == "\t" }

    /// Where the first blank line after the subject starts, or nil for a message that is all subject.
    private static func endOfSubject(in message: String) -> String.Index? {
        var lineStart = message.startIndex
        while let newline = message[lineStart...].firstIndex(of: "\n") {
            let next = message.index(after: newline)
            let lineEnd = message[next...].firstIndex(of: "\n") ?? message.endIndex
            if message[next..<lineEnd].allSatisfy(isBlank) { return newline }
            lineStart = next
        }
        return nil
    }
}

import Foundation

/// Parses the output of `git log` in the format produced by `LogFormat.formatArgument`.
///
/// Incremental: feed chunks as they arrive from the stream, get back every commit that is complete so far.
struct LogParser: Sendable {
    private var records = FieldRecords(fieldCount: LogFormat.fields.count)

    init() {}

    /// Feeds one chunk of stdout and returns the commits completed by it.
    mutating func feed(_ chunk: Data) -> [Commit] {
        records.feed(chunk).compactMap(Self.parseRecord)
    }

    /// Every commit of a complete output.
    static func parse(_ data: Data) -> [Commit] {
        var parser = LogParser()
        return parser.feed(data)
    }

    private static func parseRecord(_ fields: [Data]) -> Commit? {
        func string(_ index: Int) -> String { String(decoding: fields[index], as: UTF8.self) }
        let id = string(0)
        // SHA-1 or SHA-256 object IDs.
        guard id.utf8.count == 40 || id.utf8.count == 64 else { return nil }
        let parents = string(1).split(separator: " ").map(String.init)
        let authorDate = Date(timeIntervalSince1970: TimeInterval(string(4)) ?? 0)
        let committerDate = Date(timeIntervalSince1970: TimeInterval(string(7)) ?? 0)
        return Commit(
            id: ObjectName(id),
            parents: parents.map { ObjectName($0) },
            authorName: string(2),
            authorEmail: string(3),
            authorDate: authorDate,
            committerName: string(5),
            committerEmail: string(6),
            committerDate: committerDate,
            message: string(8).trimmingCharacters(in: .whitespacesAndNewlines),
            trailers: TrailerParser.parse(string(9))
        )
    }
}

enum LogFormat {
    /// id, parents, author name, author email, author date (unix), committer name, committer email, committer date (unix), message, trailers (unfolded `Key: value` lines from git's trailer parser).
    static let fields = ["%H", "%P", "%an", "%ae", "%at", "%cn", "%ce", "%ct", "%B", "%(trailers:only,unfold)"]

    /// `--format=` argument with every field ended by NUL, which no message contains.
    static var formatArgument: String { FieldRecords.formatArgument(fields) }
}

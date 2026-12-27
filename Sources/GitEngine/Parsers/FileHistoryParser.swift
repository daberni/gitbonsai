import Foundation

/// Parses `git log -c --name-status -z` in `LogFormat` for one path: per commit its fields, each ended by NUL, then `status NUL path NUL`, for a rename `status NUL old NUL new NUL`.
/// Between the parts git writes line breaks or further NULs, depending on whether the commit is a merge. A merge shows even when it left the file as one of its parents had it; it has no status then and is dropped.
struct FileHistoryParser: Sendable {
    /// The part of a record that has no NUL yet.
    private var buffer = Data()
    private var fields: [Data] = []
    private var commit: Commit?
    private var status: String?
    private var oldPath: String?

    /// Feeds one chunk of stdout and returns the revisions completed by it.
    mutating func feed(_ chunk: Data) -> [FileRevision] {
        buffer.append(chunk)
        var revisions: [FileRevision] = []
        var start = buffer.startIndex
        while let end = buffer[start...].firstIndex(of: 0) {
            if let revision = take(buffer[start..<end]) { revisions.append(revision) }
            start = buffer.index(after: end)
        }
        buffer = Data(buffer[start...])
        return revisions
    }

    private mutating func take(_ token: Data) -> FileRevision? {
        if let status { return takePath(String(decoding: token, as: UTF8.self), status: status) }
        if fields.isEmpty {
            let start = token.drop { $0 == UInt8(ascii: "\n") }
            if start.isEmpty { return nil }
            // A status starts with a capital letter, an object name has none.
            if (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(start[start.startIndex]) {
                status = String(decoding: start, as: UTF8.self)
                return nil
            }
            fields = [start]
            return nil
        }
        fields.append(token)
        if fields.count == LogFormat.fields.count {
            commit = LogParser.parseRecord(fields)
            fields = []
        }
        return nil
    }

    /// A merge has one status letter per parent and only the path it left the file at; a rename has a score after its letter and both paths.
    private mutating func takePath(_ path: String, status: String) -> FileRevision? {
        let isRename = status.first == "R" || status.first == "C"
        if isRename, status.last?.isNumber == true, oldPath == nil {
            oldPath = path
            return nil
        }
        defer {
            self.status = nil
            oldPath = nil
        }
        let state = status.first.flatMap(FileState.init) ?? .modified
        return commit.map { FileRevision(commit: $0, file: ChangedFile(path: path, originalPath: oldPath, state: state)) }
    }
}

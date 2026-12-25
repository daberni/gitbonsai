import Foundation

/// The header of one answer of `git cat-file --batch-command` in its default format.
enum ObjectHeader: Sendable, Equatable {
    case object(ObjectName, type: String, size: Int)
    /// Not in the repository, with git's word for it: `missing`, `ambiguous` for a short object name, or `submodule` for a submodule's commit, which older versions call missing.
    case absent(String)

    /// Nil when it is no header. A name asked for may hold spaces, so an absent object is told by the last word and a found one by exactly three fields that end in a number.
    init?(_ header: Data) {
        let fields = String(decoding: header, as: UTF8.self).split(separator: " ", omittingEmptySubsequences: false)
        guard let last = fields.last, fields.count > 1 else { return nil }
        if ["missing", "ambiguous", "submodule"].contains(last) {
            self = .absent(String(last))
        } else if fields.count == 3, let size = Int(last), size >= 0 {
            self = .object(ObjectName(String(fields[0])), type: String(fields[1]), size: size)
        } else {
            return nil
        }
    }
}

struct ObjectResponse: Sendable, Equatable {
    let header: ObjectHeader
    /// Empty when only the header was asked for.
    let content: Data
}

/// Puts one answer together from the chunks a pipe delivers.
struct ObjectResponseParser {
    struct Malformed: Error {}

    let terminator: UInt8
    /// Whether the content follows the header of an object that exists.
    let readsContent: Bool
    private var header: ObjectHeader?
    private var buffer = Data()

    init(terminator: UInt8, readsContent: Bool) {
        self.terminator = terminator
        self.readsContent = readsContent
    }

    /// The answer once `chunk` completes it. git answers one request at a time, so anything beyond the answer is malformed.
    mutating func feed(_ chunk: Data) throws -> ObjectResponse? {
        buffer.append(chunk)
        if header == nil {
            guard let end = buffer.firstIndex(of: terminator) else { return nil }
            guard let read = ObjectHeader(buffer[..<end]) else { throw Malformed() }
            header = read
            buffer = Data(buffer[(end + 1)...])
            if readsContent, case .object(_, _, let size) = read { buffer.reserveCapacity(size + 1) }
        }
        guard let header else { return nil }
        guard readsContent, case .object(_, _, let size) = header else {
            guard buffer.isEmpty else { throw Malformed() }
            return ObjectResponse(header: header, content: Data())
        }
        guard buffer.count > size else { return nil }
        guard buffer.count == size + 1, buffer.last == terminator else { throw Malformed() }
        buffer.removeLast()
        return ObjectResponse(header: header, content: buffer)
    }
}

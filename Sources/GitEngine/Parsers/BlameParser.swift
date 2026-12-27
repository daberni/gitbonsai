import Foundation

/// Parses `git blame --porcelain`: per line a header `<object name> <line there> <line here> [<lines in group>]`, then, where a commit first shows, its author, summary and paths, then a tab and the line's text.
/// A commit whose lines come from more than one path repeats the paths at every group.
enum BlameParser {
    static func parse(_ data: Data) -> Blame {
        var lines: [Blame.Line] = []
        var origins: [Blame.Origin] = []
        /// The origin seen last for each commit.
        var known: [Data: Int] = [:]
        var rest = data[...]
        while let header = nextLine(&rest) {
            let fields = header.split(separator: UInt8(ascii: " "))
            guard fields.count >= 3, let originalNumber = Int(text(fields[1])) else { continue }
            let name = Data(fields[0])
            var values: [String: Data] = [:]
            var content: Data?
            while content == nil, let line = nextLine(&rest) {
                if line.first == UInt8(ascii: "\t") {
                    content = line.dropFirst()
                } else {
                    let parts = line.split(separator: UInt8(ascii: " "), maxSplits: 1)
                    values[parts.first.map(text) ?? ""] = parts.count > 1 ? parts[1] : Data()
                }
            }
            guard let content else { break }
            if let path = values["filename"] {
                let origin = origin(name: name, path: path, values: values, known: known[name].map { origins[$0] })
                let isKnown = known[name].map { origins[$0] == origin } ?? false
                if !isKnown {
                    known[name] = origins.count
                    origins.append(origin)
                }
            }
            guard let origin = known[name] else { continue }
            let hasCarriageReturn = content.last == UInt8(ascii: "\r")
            lines.append(Blame.Line(text: text(hasCarriageReturn ? content.dropLast() : content), carriageReturn: hasCarriageReturn, originalNumber: originalNumber, origin: origin))
        }
        return Blame(lines: lines, origins: origins)
    }

    /// Where a commit repeats only its paths, `known` has the rest.
    private static func origin(name: Data, path: Data, values: [String: Data], known: Blame.Origin?) -> Blame.Origin {
        // `previous <object name> <path>`
        let previous = values["previous"]?.split(separator: UInt8(ascii: " "), maxSplits: 1)
        let isUncommitted = name.allSatisfy { $0 == UInt8(ascii: "0") }
        return Blame.Origin(
            commit: isUncommitted ? nil : ObjectName(text(name)),
            authorName: values["author"].map(text) ?? known?.authorName ?? "",
            authorEmail: values["author-mail"].map { text($0).trimmingCharacters(in: CharacterSet(charactersIn: "<>")) } ?? known?.authorEmail ?? "",
            authorDate: values["author-time"].flatMap { TimeInterval(text($0)) }.map(Date.init(timeIntervalSince1970:)) ?? known?.authorDate ?? Date(timeIntervalSince1970: 0),
            subject: values["summary"].map(text) ?? known?.subject ?? "",
            path: QuotedPath.unquoted(path),
            previous: previous.flatMap { $0.count == 2 ? Blame.Version(commit: ObjectName(text($0[0])), path: QuotedPath.unquoted($0[1])) : nil }
        )
    }

    private static func nextLine(_ rest: inout Data) -> Data? {
        guard !rest.isEmpty else { return nil }
        let end = rest.firstIndex(of: UInt8(ascii: "\n")) ?? rest.endIndex
        defer { rest = rest[min(end + 1, rest.endIndex)...] }
        return rest[rest.startIndex..<end]
    }

    private static func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }
}

/// A path in output without `-z`: git puts one with a quote, a backslash or a control character in double quotes and escapes these as C does.
enum QuotedPath {
    static func unquoted(_ data: Data) -> String {
        let quote = UInt8(ascii: "\"")
        guard data.count >= 2, data.first == quote, data.last == quote else { return String(decoding: data, as: UTF8.self) }
        var bytes: [UInt8] = []
        var rest = data.dropFirst().dropLast()[...]
        while let byte = rest.popFirst() {
            guard byte == UInt8(ascii: "\\"), let escaped = rest.popFirst() else {
                bytes.append(byte)
                continue
            }
            if (UInt8(ascii: "0")...UInt8(ascii: "3")).contains(escaped) {
                let digits = [escaped] + rest.prefix(2)
                rest = rest.dropFirst(2)
                bytes.append(digits.reduce(0) { $0 << 3 | ($1 - UInt8(ascii: "0")) })
            } else {
                bytes.append(escapes[escaped] ?? escaped)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The letters git uses for control characters; a quote and a backslash stand for themselves.
    private static let escapes: [UInt8: UInt8] = [
        UInt8(ascii: "a"): 0x07,
        UInt8(ascii: "b"): 0x08,
        UInt8(ascii: "t"): 0x09,
        UInt8(ascii: "n"): 0x0A,
        UInt8(ascii: "v"): 0x0B,
        UInt8(ascii: "f"): 0x0C,
        UInt8(ascii: "r"): 0x0D,
    ]
}

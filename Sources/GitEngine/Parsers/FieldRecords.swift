import Foundation

/// Output of a `--format` that ends every field with a NUL byte (`%x00`, or `%00` for `for-each-ref`), with the same number of fields in every record.
/// git ends a message at its first NUL byte, so no field holds one, while any other control byte may appear in a message; git's newline after each record is dropped.
struct FieldRecords: Sendable {
    let fieldCount: Int
    private var buffer = Data()

    init(fieldCount: Int) {
        self.fieldCount = fieldCount
    }

    /// The `--format=` argument that ends each of `fields` with `terminator`.
    static func formatArgument(_ fields: [String], terminator: String = "%x00") -> String {
        "--format=" + fields.map { $0 + terminator }.joined()
    }

    /// Feeds one chunk of stdout and returns the records completed by it; a record cut off by the end of the stream is never returned.
    mutating func feed(_ chunk: Data) -> [[Data]] {
        buffer.append(chunk)
        var records: [[Data]] = []
        var fields: [Data] = []
        var recordStart = buffer.startIndex
        var fieldStart = recordStart
        while let end = buffer[fieldStart...].firstIndex(of: 0) {
            fields.append(fields.isEmpty ? buffer[fieldStart..<end].drop { $0 == 0x0A } : buffer[fieldStart..<end])
            fieldStart = buffer.index(after: end)
            if fields.count == fieldCount {
                records.append(fields)
                fields = []
                recordStart = fieldStart
            }
        }
        if recordStart > buffer.startIndex { buffer = Data(buffer[recordStart...]) }
        return records
    }

    /// The fields of every record of a complete output, as text.
    static func parse(_ data: Data, fieldCount: Int) -> [[String]] {
        var records = FieldRecords(fieldCount: fieldCount)
        return records.feed(data).map { $0.map { String(decoding: $0, as: UTF8.self) } }
    }
}

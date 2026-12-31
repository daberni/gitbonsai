import Foundation

/// A text file while it is edited: its bytes as they were read, the text shown for them, and how to write an edited text back. Encoding, byte order mark, the line ending of each line and a missing final newline stay as they are; bytes that would not come back the same are refused at once.
public struct EditableText: Sendable {
    public enum Failure: Error, Equatable {
        /// Not text, or text that cannot be written back byte for byte.
        case notEditable
        /// The edited text has characters the file's encoding does not know.
        case notInEncoding
    }

    /// The file these conventions belong to.
    public let data: Data
    /// The text as the viewer shows it.
    public let document: TextDocument

    public init(_ data: Data) throws(Failure) {
        let (decoded, encoding) = TextDocument.decode(data)
        let isWide = encoding == .utf16LittleEndian || encoding == .utf16BigEndian
        guard isWide || !data.contains(0), encoding.encode(decoded) == data else { throw .notEditable }
        let document = TextDocument(data: data)
        guard !TextDocument.hasForeignLineBreaks(document.text) else { throw .notEditable }
        self.init(data: data, document: document)
    }

    private init(data: Data, document: TextDocument) {
        self.data = data
        self.document = document
    }

    /// The file with the edited `document` as its content.
    public func replacing(with document: TextDocument) throws(Failure) -> EditableText {
        guard document.text != self.document.text else { return self }
        var content = document.text
        if !content.isEmpty, !document.endsWithoutNewline { content += "\n" }
        if !document.carriageReturns.isEmpty {
            // By bytes, since CR LF is one character to Swift.
            let lines = content.utf8.split(separator: 0x0A, omittingEmptySubsequences: false)
            content = lines.enumerated().map { line, bytes in
                String(Substring(bytes)) + (line < lines.count - 1 && document.carriageReturns.contains(line) ? "\r" : "")
            }.joined(separator: "\n")
        }
        guard let data = document.encoding.encode(content) else { throw .notInEncoding }
        return EditableText(data: data, document: document)
    }
}

private extension TextDocument.Encoding {
    /// The bytes of a file with this text; nil when it has characters the encoding does not know.
    func encode(_ text: String) -> Data? {
        switch self {
        case .utf8: Data(text.utf8)
        case .utf8WithBOM: Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)
        case .utf16LittleEndian: text.data(using: .utf16LittleEndian).map { Data([0xFF, 0xFE]) + $0 }
        case .utf16BigEndian: text.data(using: .utf16BigEndian).map { Data([0xFE, 0xFF]) + $0 }
        case .fallbackWindowsLatin1: text.data(using: .windowsCP1252)
        }
    }
}

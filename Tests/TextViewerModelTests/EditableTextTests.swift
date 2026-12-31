import Foundation
import Testing
@testable import TextViewerModel

struct EditableTextTests {
    /// The bytes after `new` took the place of `old`, or of the whole text, or was added at its end.
    private func edited(_ bytes: Data, _ old: String? = nil, with new: String) throws -> Data {
        let file = try EditableText(bytes)
        var document = file.document
        let text = document.text as NSString
        _ = document.replace(old.map { $0.isEmpty ? NSRange(location: 0, length: text.length) : text.range(of: $0) } ?? NSRange(location: text.length, length: 0), with: new)
        return try file.replacing(with: document).data
    }

    private func edited(_ text: String, _ old: String? = nil, with new: String) throws -> String {
        String(decoding: try edited(Data(text.utf8), old, with: new), as: UTF8.self)
    }

    @Test func lineEndingsStayWithTheirLines() throws {
        #expect(try edited("a\r\nb\r\n", with: "!\nc") == "a\r\nb!\r\nc\r\n")
        #expect(try edited("a\r\nb\nc\r\nd\n", "b", with: "x\ny") == "a\r\nx\ny\nc\r\nd\n")
        #expect(try edited("a\r\nb\nc\r\nd\n", "b\n", with: "") == "a\r\nc\r\nd\n")
        #expect(try edited("a\nb\r\n", "a", with: "new\na") == "new\na\nb\r\n")
        // Whole lines taken from the end of the line above, and added before a line that ends otherwise.
        #expect(try edited("a\r\nb\nc\n", "\nb", with: "") == "a\r\nc\n")
        #expect(try edited("a\nb\r\nc\n", "b\n", with: "new\nb\n") == "a\nnew\r\nb\r\nc\n")
        #expect(try edited("a\nb\nc\r\n", "b\n", with: "b\nnew\n") == "a\nb\nnew\nc\r\n")
    }

    /// Each line of a file with one kind of ending keeps it through any edits, their undo and the saves between them.
    @Test(arguments: ["\n", "\r\n"], [true, false]) func oneKindOfEndingStays(ending: String, endsWithNewline: Bool) throws {
        let start = (0..<6).map { "line \($0)" }.joined(separator: ending) + (endsWithNewline ? ending : "")
        var file = try EditableText(Data(start.utf8))
        var document = file.document
        var undo: [(NSRange, String)] = []
        var generator = SystemRandomNumberGenerator()
        func assertEndings() throws {
            file = try file.replacing(with: document)
            let expected = document.text.isEmpty ? "" : document.text + (endsWithNewline ? "\n" : "")
            #expect(String(decoding: file.data, as: UTF8.self) == expected.replacingOccurrences(of: "\n", with: ending))
        }
        for step in 0..<300 {
            let location = Int.random(in: 0...document.length, using: &generator)
            let range = NSRange(location: location, length: Int.random(in: 0...min(12, document.length - location), using: &generator))
            let new = try #require(["", "x", "\n", "a\nb", "\n\nc\n"].randomElement())
            undo.append((NSRange(location: location, length: new.utf16.count), (document.text as NSString).substring(with: range)))
            _ = document.replace(range, with: new)
            if step % 3 == 0 { try assertEndings() }
        }
        for (range, old) in undo.reversed() { _ = document.replace(range, with: old) }
        try assertEndings()
        #expect(file.data == Data(start.utf8))
    }

    @Test func aMissingFinalNewlineStaysMissing() throws {
        #expect(try edited("a\nb", with: "!") == "a\nb!")
        #expect(try edited("a\r\nb", with: "\nc") == "a\r\nb\r\nc")
        #expect(try edited("a\r\nb", "\nb", with: "") == "a")
        #expect(try edited("a\n", with: "\n") == "a\n\n")
    }

    @Test func anEmptyFileTakesTextAndGivesItBack() throws {
        #expect(try edited("", with: "a") == "a\n")
        #expect(try edited("a\nb\n", "", with: "") == "")
        #expect(try edited("\n", with: "") == "\n")
    }

    @Test(arguments: [
        Data([0xEF, 0xBB, 0xBF]) + Data("ä\r\nb\r\n".utf8),
        Data([0xFF, 0xFE]) + "ä\r\nb\r\n".data(using: .utf16LittleEndian)!,
        Data([0xFE, 0xFF]) + "ä\r\nb\r\n".data(using: .utf16BigEndian)!,
        "ä\r\nb\r\n".data(using: .windowsCP1252)!,
    ]) func theEncodingStays(bytes: Data) throws {
        let saved = try edited(bytes, with: "é")
        #expect(TextDocument(data: saved).encoding == TextDocument(data: bytes).encoding)
        #expect(TextDocument(data: saved).text == "ä\nbé")
        #expect(TextDocument(data: saved).carriageReturns == [0, 1])
        #expect(try edited(saved, "é", with: "") == bytes)
    }

    @Test func charactersOutsideTheEncodingAreRefused() throws {
        let file = try EditableText(Data([0x63, 0xE9, 0x0A]))
        #expect(throws: EditableText.Failure.notInEncoding) { try file.replacing(with: TextDocument(lines: ["漢"], encoding: file.document.encoding)) }
    }

    /// What would not come back byte for byte, or stand in other lines in the text view than in the file.
    @Test(arguments: [Data([0x61, 0x00, 0x62]), Data([0x81, 0x0A]), Data("a\rb\n".utf8), Data("a\u{2028}b\n".utf8), Data("a\r\r\nb".utf8)])
    func otherBytesAreNotEditable(bytes: Data) {
        #expect(throws: EditableText.Failure.notEditable) { try EditableText(bytes) }
    }

    @Test func aSavedTextIsTheNextStart() throws {
        let file = try EditableText(Data("a\r\nb".utf8))
        var document = file.document
        _ = document.replace(NSRange(location: 3, length: 0), with: "\nc\n")
        let first = try file.replacing(with: document)
        #expect(String(decoding: first.data, as: UTF8.self) == "a\r\nb\r\nc\r\n")
        #expect(try first.replacing(with: first.document).data == first.data)
        _ = document.replace(NSRange(location: 5, length: 1), with: "")
        #expect(String(decoding: try first.replacing(with: document).data, as: UTF8.self) == "a\r\nb\r\nc")
    }
}

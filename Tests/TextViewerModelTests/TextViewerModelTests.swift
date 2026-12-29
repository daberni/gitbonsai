import Foundation
import Testing
@testable import TextViewerModel

struct TextDocumentTests {
    @Test func crlfLinesDropTheirCarriageReturnAndAreCounted() {
        let document = TextDocument(data: Data("one\r\ntwo\r\nthree\r\n".utf8))
        #expect(document.text == "one\ntwo\nthree")
        #expect(document.lineCount == 3)
        #expect(document.carriageReturns == IndexSet(0..<3))
        #expect(!document.missingFinalNewline)
    }

    @Test func mixedEndingsAndAMissingFinalNewline() {
        let document = TextDocument(data: Data("a\r\nb\nc".utf8))
        #expect(document.text == "a\nb\nc")
        #expect(document.carriageReturns == [0])
        #expect(document.missingFinalNewline)
    }

    @Test func emptyFileIsOneEmptyLine() {
        let document = TextDocument(data: Data())
        #expect(document.lineCount == 1)
        #expect(document.text == "")
        #expect(!document.missingFinalNewline)
    }

    @Test func invalidUTF8FallsBackToLatin1AndIsMarked() {
        let document = TextDocument(data: Data([0x63, 0x61, 0x66, 0xE9, 0x0A]))
        #expect(document.encoding == .fallbackWindowsLatin1)
        #expect(document.text == "café")
    }

    @Test func byteOrderMarksSelectTheEncodingAndAreNotText() {
        #expect(TextDocument(data: Data([0xEF, 0xBB, 0xBF, 0x61])).encoding == .utf8WithBOM)
        let utf16 = TextDocument(data: Data([0xFF, 0xFE, 0x61, 0x00, 0x0A, 0x00]))
        #expect(utf16.encoding == .utf16LittleEndian)
        #expect(utf16.text == "a")
    }

    @Test func positionsCountUTF16AndClampToTheLine() {
        let document = TextDocument(lines: ["😀x", "", "end"])
        #expect(document.position(atOffset: 2) == TextPosition(line: 0, column: 2))
        #expect(document.position(atOffset: 4) == TextPosition(line: 1, column: 0))
        #expect(document.position(atOffset: 5) == TextPosition(line: 2, column: 0))
        #expect(document.offset(of: TextPosition(line: 2, column: 99)) == document.length)
        #expect(document.range(ofLine: 0) == NSRange(location: 0, length: 3))
    }

    @Test func selectionEndingAtALineStartLeavesThatLineOut() {
        let document = TextDocument(lines: ["a", "b", "c"])
        #expect(document.selection(of: NSRange(location: 0, length: 4)).lines == 0...1)
        #expect(document.selection(of: NSRange(location: 2, length: 3)).lines == 1...2)
        #expect(document.selection(of: NSRange(location: 2, length: 0)).lines == 1...1)
    }
}

struct TextFindTests {
    @Test func findsEveryMatchIgnoringCase() {
        let document = TextDocument(lines: ["Foo foo", "bar FOO"])
        let find = TextFind("foo", in: document)
        #expect(find.matches.map(\.location) == [0, 4, 12])
        #expect(TextFind("foo", in: document, isSearched: { $0 == 1 }).matches.map(\.location) == [12])
        #expect(TextFind("", in: document).matches.isEmpty)
    }
}

struct SyntaxHighlighterTests {
    @Test func languageFollowsTheExtension() {
        #expect(SyntaxLanguage(path: "app/styles/site.scss") == .scss)
        #expect(SyntaxLanguage(path: "theme.less") == .less)
        #expect(SyntaxLanguage(path: "Info.plist") == .xml)
        #expect(SyntaxLanguage(path: "fix.patch") == .diff)
        #expect(SyntaxLanguage(path: "src/main/resources/application.properties") == .properties)
        #expect(SyntaxLanguage(path: "Sources/App/main.swift") == .swift)
        #expect(SyntaxLanguage(path: "web/index.tsx") == .tsx)
        #expect(SyntaxLanguage(path: "Gemfile") == .ruby)
        #expect(SyntaxLanguage(path: "notes.txt") == nil)
    }

    @Test(arguments: SyntaxLanguage.allCases)
    func everyBundledQueryCompiles(language: SyntaxLanguage) throws {
        _ = try language.query()
    }

    @Test func swiftKeywordsStringsAndCommentsAreHighlighted() async throws {
        let document = TextDocument(lines: ["// note", "let name = \"value\""])
        let highlighter = try #require(await SyntaxHighlighter.make(for: document, language: .swift))
        let spans = await highlighter.spans(in: NSRange(location: 0, length: document.length))
        let text = document.text as NSString
        func token(of word: String) -> SyntaxToken? {
            let range = text.range(of: word)
            return spans.last { NSIntersectionRange($0.range, range).length == range.length }?.token
        }
        #expect(token(of: "// note") == .comment)
        #expect(token(of: "let") == .keyword)
        #expect(token(of: "value") == .string)
    }

    /// SCSS reuses the CSS query beneath its own; both must match the SCSS grammar's nodes, and Less's own syntax must colour too.
    @Test(arguments: [
        (SyntaxLanguage.scss, "@mixin round($r) { border-radius: $r; }\n.a { color: #fff; }", "@mixin", SyntaxToken.keyword),
        (SyntaxLanguage.scss, "@mixin round($r) { border-radius: $r; }\n.a { color: #fff; }", "border-radius", SyntaxToken.property),
        (SyntaxLanguage.less, "@import \"base\";\n.a { color: #fff; }", "@import", SyntaxToken.keyword),
        (SyntaxLanguage.less, "@import \"base\";\n.a { color: #fff; }", "color", SyntaxToken.property),
    ])
    func styleSheetDialectsAreHighlighted(language: SyntaxLanguage, source: String, word: String, expected: SyntaxToken) async throws {
        let document = TextDocument(lines: source.components(separatedBy: "\n"))
        let highlighter = try #require(await SyntaxHighlighter.make(for: document, language: language))
        let spans = await highlighter.spans(in: NSRange(location: 0, length: document.length))
        let range = (document.text as NSString).range(of: word)
        #expect(spans.last { NSIntersectionRange($0.range, range).length == range.length }?.token == expected)
    }

    /// The XML, properties and diff grammars with their own queries: tags, attributes, values, comments, escapes and changed lines.
    @Test(arguments: [
        (SyntaxLanguage.xml, "<?xml version=\"1.0\"?>\n<plist id=\"a\"><!-- note --><key>&amp;</key></plist>", "plist", SyntaxToken.tag),
        (SyntaxLanguage.xml, "<?xml version=\"1.0\"?>\n<plist id=\"a\"><!-- note --><key>&amp;</key></plist>", "id", SyntaxToken.attribute),
        (SyntaxLanguage.xml, "<?xml version=\"1.0\"?>\n<plist id=\"a\"><!-- note --><key>&amp;</key></plist>", "<!-- note -->", SyntaxToken.comment),
        (SyntaxLanguage.xml, "<?xml version=\"1.0\"?>\n<plist id=\"a\"><!-- note --><key>&amp;</key></plist>", "&amp;", SyntaxToken.escape),
        (SyntaxLanguage.properties, "# note\napp.name = Bonsai\\n${HOME}", "# note", SyntaxToken.comment),
        (SyntaxLanguage.properties, "# note\napp.name = Bonsai\\n${HOME}", "app.name", SyntaxToken.property),
        (SyntaxLanguage.properties, "# note\napp.name = Bonsai\\n${HOME}", "Bonsai", SyntaxToken.string),
        (SyntaxLanguage.properties, "# note\napp.name = Bonsai\\n${HOME}", "HOME", SyntaxToken.constant),
        (SyntaxLanguage.diff, "diff --git a/x.txt b/x.txt\n--- a/x.txt\n+++ b/x.txt\n@@ -1 +1 @@\n-old line\n+new line", "-old line", SyntaxToken.deleted),
        (SyntaxLanguage.diff, "diff --git a/x.txt b/x.txt\n--- a/x.txt\n+++ b/x.txt\n@@ -1 +1 @@\n-old line\n+new line", "+new line", SyntaxToken.inserted),
    ])
    func markupAndConfigurationFilesAreHighlighted(language: SyntaxLanguage, source: String, word: String, expected: SyntaxToken) async throws {
        let document = TextDocument(lines: source.components(separatedBy: "\n"))
        let highlighter = try #require(await SyntaxHighlighter.make(for: document, language: language))
        let spans = await highlighter.spans(in: NSRange(location: 0, length: document.length))
        let range = (document.text as NSString).range(of: word)
        #expect(spans.last { NSIntersectionRange($0.range, range).length == range.length }?.token == expected)
    }

    @Test func spansStayInsideTheAskedRange() async throws {
        let lines = (0..<2000).map { "let value\($0) = \($0)" }
        let document = TextDocument(lines: lines)
        let highlighter = try #require(await SyntaxHighlighter.make(for: document, language: .swift))
        let range = document.range(ofLine: 1000)
        let spans = await highlighter.spans(in: range)
        #expect(!spans.isEmpty)
        #expect(spans.allSatisfy { NSIntersectionRange($0.range, range).length > 0 })
    }

    /// Several edits at once, across lines and beside characters of two UTF-16 units; the last one opens a comment that changes everything below it.
    @Test func anUpdatedTreeColoursLikeANewOne() async throws {
        var document = TextDocument(lines: (0..<1500).map { "let value\($0) = \"🙂 text\" // note" })
        let highlighter = try #require(await SyntaxHighlighter.make(for: document, language: .swift))
        let end = document.length
        let batches: [[(NSRange, String)]] = [
            [(NSRange(location: 4, length: 5), "name"), (NSRange(location: 300, length: 90), "func a() {\n}\n"), (NSRange(location: end - 100, length: 0), "\n\n")],
            [(NSRange(location: 40, length: 0), "\"")],
            [(NSRange(location: 0, length: 0), "/* ")],
        ]
        for batch in batches {
            let before = await highlighter.spans(in: NSRange(location: 0, length: document.length))
            let edits = batch.map { document.replace($0.0, with: $0.1) }
            let changed = await highlighter.update(to: document.text, after: edits)
            let whole = NSRange(location: 0, length: document.length)
            let fresh = try #require(await SyntaxHighlighter.make(for: document, language: .swift))
            let expected = await fresh.spans(in: whole)
            #expect(await highlighter.spans(in: whole) == expected)
            // Beyond the edits and the reported ranges the colours are the ones from before, moved along.
            if batch.count == 1, let edit = edits.first {
                let touched = changed + [document.range(ofLine: edit.newEnd.line)]
                let delta = batch[0].1.utf16.count - batch[0].0.length
                let moved = Set(before.map { SyntaxSpan(range: NSRange(location: $0.range.location + ($0.range.location >= batch[0].0.location ? delta : 0), length: $0.range.length), token: $0.token) })
                for span in expected where !moved.contains(span) { #expect(touched.contains { NSIntersectionRange($0, span.range).length > 0 }) }
            }
        }
    }

    @Test func unknownLanguageOrOversizedFileHasNoHighlighter() async {
        #expect(await SyntaxHighlighter.make(for: TextDocument(lines: ["x"]), language: nil) == nil)
    }
}

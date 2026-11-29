import System
import XCTest
import GitEngine
@testable import GitBonsai

/// The runs a diff line is drawn with: invisible and control characters, byte order marks, intraline changes and whole-file line-ending conversions.
final class DiffLineTextTests: XCTestCase {
    private func fixture() throws -> FixtureRepo {
        let fixture = try FixtureRepo()
        try fixture.git("config", "core.autocrlf", "false")
        return fixture
    }

    private func commitBytes(_ fixture: FixtureRepo, _ path: String, _ bytes: Data, message: String) throws {
        try bytes.write(to: fixture.url.appendingPathComponent(path))
        try fixture.git("add", "-A")
        try fixture.git("commit", "-q", "-m", message)
    }

    private func headDiff(_ fixture: FixtureRepo, _ path: String) async throws -> FileDiff {
        let worktree = try await Worktree.open(containing: FilePath(fixture.path))
        var options = LogOptions()
        options.limit = 1
        var head: Commit?
        for try await commit in worktree.log(options) { head = commit }
        let diff = try await worktree.diff(of: path, in: .commit(try XCTUnwrap(head)))
        return try XCTUnwrap(diff)
    }

    private func visibleRuns(_ line: DiffLine, change: IntralineChange? = nil, invisibles: Bool = true) -> [DiffLineText.Run] {
        DiffLineText.runs(line.text, options: DiffLineText.Options(showsInvisibles: invisibles, isChanged: line.kind != .context, isFileStart: line.oldNumber == 1 || line.newNumber == 1, marksCarriageReturn: invisibles && line.carriageReturn, carriageReturnEmphasized: change?.lineEndingChanged ?? false, emphasis: change?.range))
    }

    /// The commit from the report: an Eclipse `.classpath` from git-svn with CR LF endings, two entries moved. The CR used to stay in the text and AppKit laid each line out as two.
    func testOldCommitWithCRLFIsNoConversionAndDrawsNoControlCharacters() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let old = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<classpath>", "\t<classpathentry kind=\"src\" path=\"src/main/java\"/>", "\t<classpathentry kind=\"src\" path=\"src/test/java\"/>", "\t<classpathentry kind=\"output\" path=\"target/classes\"/>", "</classpath>"]
        let new = [old[0], old[1], old[3], old[2], old[4], old[5]]
        try commitBytes(fixture, ".classpath", Data((old.joined(separator: "\r\n") + "\r\n").utf8), message: "base")
        try commitBytes(fixture, ".classpath", Data((new.joined(separator: "\r\n") + "\r\n").utf8), message: "making modules")

        let diff = try await headDiff(fixture, ".classpath")
        let lines = diff.hunks.flatMap(\.lines)
        XCTAssertNil(diff.lineEndingConversion, "only some lines changed")
        for line in lines {
            let runs = visibleRuns(line, invisibles: false)
            XCTAssertFalse(runs.contains { $0.text.unicodeScalars.contains { $0.value < 0x20 } }, "control characters never reach the drawing")
        }
    }
    func testWholeFileConvertedToCRLFIsOneConversion() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        try commitBytes(fixture, "unix.txt", Data("a\n\tb\nc".utf8), message: "base")
        try commitBytes(fixture, "unix.txt", Data("a\r\n\tb\r\nc".utf8), message: "convert")

        let diff = try await headDiff(fixture, "unix.txt")
        let conversion = try XCTUnwrap(diff.lineEndingConversion)
        XCTAssertEqual(conversion.from, .lf)
        XCTAssertEqual(conversion.to, .crlf)
    }
    func testMixedEndingsMarkTheLinesThatChanged() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        try commitBytes(fixture, "mixed.txt", Data("first\nsecond\nthird\n".utf8), message: "base")
        try commitBytes(fixture, "mixed.txt", Data("first\r\nsecond\nthird line\r\n".utf8), message: "mixed")

        let diff = try await headDiff(fixture, "mixed.txt")
        XCTAssertNil(diff.lineEndingConversion, "a context line and a content change rule out a pure conversion")
        let lines = diff.hunks[0].lines
        let changes = IntralineDiff.changes(in: lines)
        let firstAdded = try XCTUnwrap(lines.firstIndex { $0.kind == .added && $0.text == "first" })
        XCTAssertEqual(changes[firstAdded], IntralineChange(range: nil, lineEndingChanged: true))
        XCTAssertEqual(visibleRuns(lines[firstAdded], change: changes[firstAdded]).last, DiffLineText.Run(kind: .marker, text: "␍", emphasized: true))
        let context = try XCTUnwrap(lines.first { $0.kind == .context })
        XCTAssertFalse(context.carriageReturn)
        let thirdAdded = try XCTUnwrap(lines.firstIndex { $0.kind == .added && $0.text == "third line" })
        XCTAssertEqual(changes[thirdAdded]?.range, 5..<10)
    }
    func testBOMOnlyChangeShowsABadgeOnTheFirstLine() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        try commitBytes(fixture, "bom.txt", Data("<?xml?>\nrest\n".utf8), message: "base")
        try commitBytes(fixture, "bom.txt", Data([0xEF, 0xBB, 0xBF]) + Data("<?xml?>\nrest\n".utf8), message: "bom")

        let diff = try await headDiff(fixture, "bom.txt")
        let lines = diff.hunks[0].lines
        let changes = IntralineDiff.changes(in: lines)
        let added = try XCTUnwrap(lines.firstIndex { $0.kind == .added })
        XCTAssertEqual(lines[added].text, "\u{FEFF}<?xml?>")
        XCTAssertEqual(changes[added]?.range, 0..<1)
        XCTAssertEqual(visibleRuns(lines[added], change: changes[added]), [DiffLineText.Run(kind: .badge, text: "BOM", emphasized: true), DiffLineText.Run(kind: .text, text: "<?xml?>")])
        XCTAssertEqual(visibleRuns(lines[added], invisibles: false), [DiffLineText.Run(kind: .text, text: "<?xml?>")])
    }
    func testNBSPAndZeroWidthSpaceGetBadges() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        try commitBytes(fixture, "price.txt", Data("10 EUR\nhello world\n".utf8), message: "base")
        try commitBytes(fixture, "price.txt", Data("10\u{00A0}EUR\nhello\u{200B} world\n".utf8), message: "nbsp")

        let diff = try await headDiff(fixture, "price.txt")
        let lines = diff.hunks[0].lines
        let changes = IntralineDiff.changes(in: lines)
        let nbsp = try XCTUnwrap(lines.firstIndex { $0.kind == .added && $0.text.hasPrefix("10") })
        XCTAssertEqual(visibleRuns(lines[nbsp], change: changes[nbsp]), [DiffLineText.Run(kind: .text, text: "10"), DiffLineText.Run(kind: .badge, text: "NBSP", emphasized: true), DiffLineText.Run(kind: .text, text: "EUR")])
        let removed = try XCTUnwrap(lines.firstIndex { $0.kind == .removed && $0.text.hasPrefix("10") })
        XCTAssertEqual(visibleRuns(lines[removed], change: changes[removed])[1], DiffLineText.Run(kind: .text, text: " ", emphasized: true))
        let zwsp = try XCTUnwrap(lines.firstIndex { $0.kind == .added && $0.text.hasPrefix("hello") })
        XCTAssertTrue(visibleRuns(lines[zwsp], change: changes[zwsp]).contains(DiffLineText.Run(kind: .badge, text: "ZWSP", emphasized: true)))
        XCTAssertEqual(visibleRuns(lines[zwsp], invisibles: false).map(\.text).joined(), "hello\u{200B} world", "without the option the text stays as it is")
    }
    /// Tabs and trailing spaces only in changed lines; control characters always, since AppKit would break or hide them.
    func testWhitespaceAndControlCharacters() {
        let changed = DiffLineText.Options(showsInvisibles: true, isChanged: true)
        XCTAssertEqual(DiffLineText.runs("\tx  ", options: changed), [DiffLineText.Run(kind: .marker, text: "→"), DiffLineText.Run(kind: .text, text: "   x"), DiffLineText.Run(kind: .marker, text: "··")])
        let context = DiffLineText.Options(showsInvisibles: true, isChanged: false)
        XCTAssertEqual(DiffLineText.runs("\tx  ", options: context), [DiffLineText.Run(kind: .text, text: "    x  ")])
        let hidden = DiffLineText.Options(showsInvisibles: false)
        XCTAssertEqual(DiffLineText.runs("a\u{1B}[0m\u{0}b\u{7F}", options: hidden), [DiffLineText.Run(kind: .text, text: "a"), DiffLineText.Run(kind: .marker, text: "␛"), DiffLineText.Run(kind: .text, text: "[0m"), DiffLineText.Run(kind: .marker, text: "␀"), DiffLineText.Run(kind: .text, text: "b"), DiffLineText.Run(kind: .marker, text: "␡")])
        XCTAssertEqual(DiffLineText.runs("a\u{2028}b\u{85}\r", options: hidden).filter { $0.kind != .text }.map(\.text), ["LSEP", "U+0085", "␍"])
    }
    /// Styles count scalars of the text, so a tab expanded to spaces or a character outside the BMP never shifts a colour onto its neighbour.
    func testStylesFollowScalarsAcrossTabsAndWideCharacters() {
        var options = DiffLineText.Options(showsInvisibles: false, tabWidth: 2)
        options.styles = [DiffLineText.StyledRange(range: 3..<6, style: 1)]
        let runs = DiffLineText.runs("\t😀 let x", options: options)
        XCTAssertEqual(runs.map(\.text), ["  😀 ", "let", " x"])
        XCTAssertEqual(runs.map(\.style), [nil, 1, nil])
    }
}

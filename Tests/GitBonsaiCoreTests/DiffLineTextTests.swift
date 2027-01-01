import GitBonsaiTestSupport
import System
import XCTest
import GitEngine
@testable import GitBonsaiCore

/// What the diff marks within lines: intraline changes, changed line endings, byte order marks and whole-file line-ending conversions.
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
        let head = await worktree.repository.readCommit("main")
        let diff = try await worktree.diff(of: path, in: .commit(try XCTUnwrap(head)))
        return try XCTUnwrap(diff)
    }

    /// The commit from the report: an Eclipse `.classpath` from git-svn with CR LF endings, two entries moved.
    func testOldCommitWithCRLFIsNoConversion() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let old = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<classpath>", "\t<classpathentry kind=\"src\" path=\"src/main/java\"/>", "\t<classpathentry kind=\"src\" path=\"src/test/java\"/>", "\t<classpathentry kind=\"output\" path=\"target/classes\"/>", "</classpath>"]
        let new = [old[0], old[1], old[3], old[2], old[4], old[5]]
        try commitBytes(fixture, ".classpath", Data((old.joined(separator: "\r\n") + "\r\n").utf8), message: "base")
        try commitBytes(fixture, ".classpath", Data((new.joined(separator: "\r\n") + "\r\n").utf8), message: "making modules")

        let diff = try await headDiff(fixture, ".classpath")
        XCTAssertNil(diff.lineEndingConversion, "only some lines changed")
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
        XCTAssertEqual(changes[firstAdded], IntralineChange(range: nil))
        let context = try XCTUnwrap(lines.first { $0.kind == .context })
        XCTAssertFalse(context.carriageReturn)
        let thirdAdded = try XCTUnwrap(lines.firstIndex { $0.kind == .added && $0.text == "third line" })
        XCTAssertEqual(changes[thirdAdded]?.range, 5..<10)
    }
    func testBOMOnlyChangeIsTheFirstScalarOfTheFirstLine() async throws {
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
    }

    /// Two emoji share the first half of their surrogate pairs, and two others the second.
    func testAChangeTakesWholeCharactersInUTF16Columns() {
        for (old, new) in [("😀 a😀b", "😀 a😁b"), ("😀 a😀b", "😀 a🐀b")] {
            let lines = [DiffLine(kind: .removed, text: old, oldNumber: 1, newNumber: nil), DiffLine(kind: .added, text: new, oldNumber: nil, newNumber: 1)]
            let changes = IntralineDiff.changes(in: lines)
            XCTAssertEqual(changes[0]?.range, 4..<6, old)
            XCTAssertEqual(changes[1]?.range, 4..<6, new)
        }
    }

    /// The columns are those of the text view.
    func testSyntaxColoursAreInUTF16Columns() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let start = "/* 😀😀 */ \"text\"; "
        let long = start + String(repeating: "call(1);", count: 2500)
        try commitBytes(fixture, "min.js", Data("before();\n\(start)\nafter();\n".utf8), message: "base")
        try commitBytes(fixture, "min.js", Data("before();\n\(long)\nafter(\"end\");\n".utf8), message: "minify")

        let worktree = try await Worktree.open(containing: FilePath(fixture.path))
        let head = await worktree.repository.readCommit("main")
        let source = DiffSource.commit(try XCTUnwrap(head))
        let diff = try await headDiff(fixture, "min.js")
        let loaded = await DiffSyntax.load(diff, context: [], path: "min.js", source: source, from: worktree)
        let syntax = try XCTUnwrap(loaded)
        for number in [syntax.old[2], syntax.new[2]] {
            let styles = try XCTUnwrap(number).map { ($0.range, DiffSyntax.token(ofStyle: $0.style)) }
            XCTAssertEqual(styles.first { $0.1 == .comment }?.0, 0..<10)
            XCTAssertEqual(styles.first { $0.1 == .string }?.0, 11..<17)
        }
        XCTAssertGreaterThan(try XCTUnwrap(syntax.new[2]?.map(\.range.upperBound).max()), 19_000)
        XCTAssertEqual(syntax.new[3]?.first { DiffSyntax.token(ofStyle: $0.style) == .string }?.range, 6..<11, "the line after the long one has its colours")
    }
}

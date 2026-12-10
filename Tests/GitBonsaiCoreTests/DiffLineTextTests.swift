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
        var options = LogOptions()
        options.limit = 1
        var head: Commit?
        for try await commit in worktree.log(options) { head = commit }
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
}

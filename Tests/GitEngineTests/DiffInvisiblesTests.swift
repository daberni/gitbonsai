import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

/// Line endings, byte order marks, wide encodings and combining marks as git passes them through to the parsed diff.
final class DiffInvisiblesTests: XCTestCase {
    private func fixture() throws -> FixtureRepo {
        let fixture = try FixtureRepo()
        try fixture.git("config", "core.autocrlf", "false")
        return fixture
    }

    private func writeBytes(_ fixture: FixtureRepo, _ path: String, _ bytes: Data) throws {
        try bytes.write(to: fixture.url.appendingPathComponent(path))
    }

    private func commitBytes(_ fixture: FixtureRepo, _ path: String, _ bytes: Data, message: String) throws {
        try writeBytes(fixture, path, bytes)
        try fixture.git("add", "-A")
        try fixture.git("commit", "-q", "-m", message)
    }

    private func headDiff(_ fixture: FixtureRepo, _ path: String) async throws -> FileDiff {
        let history = try await fixture.worktree.collectLog()
        return try XCTUnwrapAsync(await fixture.worktree.diff(of: path, in: .commit(history[0])))
    }

    /// The commit from the report: an Eclipse `.classpath` from git-svn with CR LF endings, two entries moved. The CR used to stay in the text and AppKit laid each line out as two.
    func testOldCommitWithCRLFKeepsCarriageReturnOutOfTheText() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let old = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<classpath>", "\t<classpathentry kind=\"src\" path=\"src/main/java\"/>", "\t<classpathentry kind=\"src\" path=\"src/test/java\"/>", "\t<classpathentry kind=\"output\" path=\"target/classes\"/>", "</classpath>"]
        let new = [old[0], old[1], old[3], old[2], old[4], old[5]]
        try commitBytes(fixture, ".classpath", Data((old.joined(separator: "\r\n") + "\r\n").utf8), message: "base")
        try commitBytes(fixture, ".classpath", Data((new.joined(separator: "\r\n") + "\r\n").utf8), message: "making modules")

        let diff = try await headDiff(fixture, ".classpath")
        let lines = diff.hunks.flatMap(\.lines)
        XCTAssertFalse(lines.isEmpty)
        XCTAssertTrue(lines.allSatisfy(\.carriageReturn))
        XCTAssertFalse(lines.contains { $0.text.unicodeScalars.contains("\r") }, "no CR may reach the text a line is drawn from")
        XCTAssertEqual(lines.first?.text, old[0])
    }
    /// The raw lines keep the CR, so a hunk of a CR LF file still applies to the index.
    func testCRLFHunkStillStages() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        try commitBytes(fixture, "win.txt", Data("one\r\ntwo\r\nthree\r\n".utf8), message: "base")
        try writeBytes(fixture, "win.txt", Data("one\r\nzwei\r\nthree\r\n".utf8))
        let diff = try XCTUnwrapAsync(await fixture.worktree.diff(of: "win.txt", in: .unstaged))
        XCTAssertEqual(diff.hunks.flatMap(\.lines).filter { $0.kind == .added }.map(\.text), ["zwei"])
        try await fixture.worktree.apply(diff.hunks[0], of: diff, .stage)
        XCTAssertEqual(try fixture.objectName(":win.txt"), ObjectName(try fixture.git("hash-object", "win.txt")), "the index holds the working tree's bytes, CRs included")
    }
    func testUTF16FileIsRecognisedAsText() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let utf16 = { (text: String) in Data([0xFF, 0xFE]) + text.data(using: .utf16LittleEndian)! }
        try commitBytes(fixture, "wide.txt", utf16("Hallo\r\n"), message: "base")
        try commitBytes(fixture, "wide.txt", utf16("Hallo Welt\r\n"), message: "change")

        let diff = try await headDiff(fixture, "wide.txt")
        XCTAssertTrue(diff.isBinary)
        let history = try await fixture.worktree.collectLog()
        let encoding = await fixture.worktree.wideTextEncoding(of: diff, in: .commit(history[0]))
        XCTAssertEqual(encoding, .utf16LE(bom: true))
        XCTAssertEqual(encoding?.workingTreeEncoding, "UTF-16LE-BOM")

        try writeBytes(fixture, "wide.txt", utf16("Hallo schöne Welt\r\n"))
        let unstaged = try XCTUnwrapAsync(await fixture.worktree.diff(of: "wide.txt", in: .unstaged))
        let unstagedEncoding = await fixture.worktree.wideTextEncoding(of: unstaged, in: .unstaged)
        XCTAssertEqual(unstagedEncoding, .utf16LE(bom: true), "the working tree file is read directly")

        try commitBytes(fixture, "image.bin", Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02, 0xFF, 0x00, 0x00, 0x10]), message: "binary")
        let image = try await headDiff(fixture, "image.bin")
        let latest = try await fixture.worktree.collectLog()
        let imageEncoding = await fixture.worktree.wideTextEncoding(of: image, in: .commit(latest[0]))
        XCTAssertNil(imageEncoding)
    }
    func testWideEncodingWithoutByteOrderMark() {
        XCTAssertEqual(WideTextEncoding.detect("plain text here\n".data(using: .utf16BigEndian)!), .utf16BE(bom: false))
        XCTAssertEqual(WideTextEncoding.detect("plain text here\n".data(using: .utf16LittleEndian)!), .utf16LE(bom: false))
        XCTAssertEqual(WideTextEncoding.detect(Data([0xFF, 0xFE, 0x00, 0x00, 0x41, 0x00, 0x00, 0x00])), .utf32LE)
        XCTAssertNil(WideTextEncoding.detect(Data("plain UTF-8".utf8)))
    }
    /// A combining mark right after the sign forms one character with it; the line is still an added line.
    func testCombiningMarkAfterSignStaysAnAddedLine() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        try commitBytes(fixture, "accent.txt", Data("base\n".utf8), message: "base")
        try commitBytes(fixture, "accent.txt", Data("base\n\u{0301}e\n".utf8), message: "accent")
        let diff = try await headDiff(fixture, "accent.txt")
        let added = try XCTUnwrap(diff.hunks[0].lines.last)
        XCTAssertEqual(added.kind, .added)
        XCTAssertEqual(added.text, "\u{0301}e")
    }
}

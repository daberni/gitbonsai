import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

final class DiffWhitespaceTests: XCTestCase {
    private var fixture: FixtureRepo!

    override func setUpWithError() throws {
        fixture = try FixtureRepo(name: "whitespace")
    }

    override func tearDown() {
        fixture.remove()
    }

    private func shown(_ source: DiffSource, path: String = "f.txt", originalPath: String? = nil) async throws -> FileDiff {
        try XCTUnwrapAsync(await fixture.worktree.diff(of: path, originalPath: originalPath, in: source, ignoringWhitespace: true))
    }

    private func index(_ path: String = "f.txt") async throws -> String {
        String(decoding: try await fixture.worktree.blobData(at: .object("\(":" + path)")), as: UTF8.self)
    }

    private func working(_ path: String = "f.txt") throws -> String { try String(contentsOf: fixture.url.appendingPathComponent(path), encoding: .utf8) }

    private func changes(in hunk: DiffHunk, _ texts: String...) -> IndexSet {
        IndexSet(hunk.lines.indices.filter { hunk.lines[$0].kind != .context && texts.contains(hunk.lines[$0].text) })
    }

    // Indentation, a changed line ending and inner spaces change right beside "b" and "f", the changes that show.
    private let base = "a\nb\nc\nd\ne\nf\ng\n"
    private let edited = "  a\nB\n\tc\nd\r\ne\nF\n g\n"

    func testLeavesWhitespaceChangesOut() async throws {
        try fixture.commit("base", file: "code.txt", contents: "if x {\n\tcall()\n}\n")
        try fixture.write("code.txt", "if  x {\r\n    call ()\n\n}\n")
        let plain = try XCTUnwrapAsync(await fixture.worktree.diff(of: "code.txt", in: .unstaged))
        XCTAssertEqual(plain.stat, DiffStat(added: 3, removed: 2))
        let ignoring = try await shown(.unstaged, path: "code.txt")
        XCTAssertEqual(ignoring.stat, DiffStat(added: 1, removed: 0), "only the blank line is left")

        try fixture.write("code.txt", "if  x {\r\n    call ()\n}\n")
        let none = try await fixture.worktree.diff(of: "code.txt", in: .unstaged, ignoringWhitespace: true)
        XCTAssertNil(none, "a file whose only changes are whitespace has no diff")
    }

    func testStagesAHunkWithoutTheWhitespaceChanges() async throws {
        try fixture.commit("base", file: "f.txt", contents: base)
        try fixture.write("f.txt", edited)
        let file = try await shown(.unstaged)
        XCTAssertEqual(file.hunks.count, 1)

        try await fixture.worktree.apply(file.hunks[0], of: file, .stage)

        let staged = try await index()
        XCTAssertEqual(staged, "a\nB\nc\nd\ne\nF\ng\n")
        XCTAssertEqual(try working(), edited)
        let left = try await fixture.worktree.diff(of: "f.txt", in: .unstaged, ignoringWhitespace: true)
        XCTAssertNil(left, "only the hidden changes are left")
    }

    func testUnstagesAHunkWithoutTheWhitespaceChanges() async throws {
        try fixture.commit("base", file: "f.txt", contents: base)
        try fixture.write("f.txt", edited)
        try fixture.git("add", "f.txt")
        let file = try await shown(.staged)

        try await fixture.worktree.apply(file.hunks[0], of: file, .unstage)

        let staged = try await index()
        XCTAssertEqual(staged, "  a\nb\n\tc\nd\r\ne\nf\n g\n")
    }

    func testDiscardsAHunkWithoutTheWhitespaceChanges() async throws {
        try fixture.commit("base", file: "f.txt", contents: base)
        try fixture.write("f.txt", edited)
        let file = try await shown(.unstaged)

        try await fixture.worktree.apply(file.hunks[0], of: file, .discard)

        XCTAssertEqual(try working(), "  a\nb\n\tc\nd\r\ne\nf\n g\n")
        let staged = try await index()
        XCTAssertEqual(staged, base)
    }

    func testAppliesSelectedLinesInEveryDirection() async throws {
        try fixture.commit("base", file: "f.txt", contents: base)
        try fixture.write("f.txt", edited)
        var file = try await shown(.unstaged)
        try await fixture.worktree.apply(lines: [0: changes(in: file.hunks[0], "f", "F")], of: file, in: .unstaged, .stage)
        let staged = try await index()
        XCTAssertEqual(staged, "a\nb\nc\nd\ne\nF\ng\n")

        file = try await shown(.unstaged)
        try await fixture.worktree.apply(lines: [0: changes(in: file.hunks[0], "b", "B")], of: file, in: .unstaged, .discard)
        XCTAssertEqual(try working(), "  a\nb\n\tc\nd\r\ne\nF\n g\n")

        try fixture.write("f.txt", edited)
        try fixture.git("add", "f.txt")
        file = try await shown(.staged)
        try await fixture.worktree.apply(lines: [0: changes(in: file.hunks[0], "b", "B")], of: file, in: .staged, .unstage)
        let unstaged = try await index()
        XCTAssertEqual(unstaged, "  a\nb\n\tc\nd\r\ne\nF\n g\n")
    }

    /// A block moved into a new scope: its lines are only indented, the lines around them are new.
    func testStagesTheLinesAroundAnIndentedBlock() async throws {
        try fixture.commit("base", file: "f.txt", contents: "start\none\ntwo\nend\n")
        try fixture.write("f.txt", "start\nif x {\n    one\n    two\n}\nend\n")
        let file = try await shown(.unstaged)
        XCTAssertEqual(file.stat, DiffStat(added: 2, removed: 0))

        try await fixture.worktree.apply(file.hunks[0], of: file, .stage)

        let staged = try await index()
        XCTAssertEqual(staged, "start\nif x {\none\ntwo\n}\nend\n")
    }

    /// The final newline counts as whitespace too, so either side can lack it on a line that reads as unchanged.
    func testKeepsTheFinalNewlineOfTheSideItAppliesTo() async throws {
        for (old, new) in [("a\nb\nc", "A\nb\nc\n"), ("a\nb\nc\n", "A\nb\nc")] {
            try fixture.commit("base", file: "f.txt", contents: old)
            try fixture.write("f.txt", new)
            var file = try await shown(.unstaged)
            try await fixture.worktree.apply(file.hunks[0], of: file, .stage)
            let staged = try await index()
            XCTAssertEqual(staged, "A" + old.dropFirst())
            try fixture.git("reset", "-q")
            file = try await shown(.unstaged)
            try await fixture.worktree.apply(file.hunks[0], of: file, .discard)
            XCTAssertEqual(try working(), "a" + new.dropFirst())
        }
    }

    func testStagesLinesOfBytesThatAreNotUTF8() async throws {
        let url = fixture.url.appendingPathComponent("f.txt")
        try fixture.commit("base", file: "f.txt", contents: "x\n")
        try Data([0xE4, 0x0A, 0x62, 0x0A]).write(to: url)
        try fixture.git("commit", "-qam", "latin")
        try Data([0x20, 0xE4, 0x0A, 0x42, 0x0A]).write(to: url)
        let file = try await shown(.unstaged)

        try await fixture.worktree.apply(file.hunks[0], of: file, .stage)

        let staged = try await fixture.worktree.blobData(at: .object(":f.txt"))
        XCTAssertEqual(staged, Data([0xE4, 0x0A, 0x42, 0x0A]))
    }

    func testUntrackedFileStagesInPart() async throws {
        try fixture.commit("base")
        try fixture.write("new.txt", "\n\nhello  world\nlast\n")
        let file = try await shown(.untracked, path: "new.txt")
        XCTAssertTrue(file.isNew)
        XCTAssertEqual(file.stat.added, 4)

        try await fixture.worktree.apply(lines: [0: changes(in: file.hunks[0], "hello  world")], of: file, in: .untracked, .stage)

        let staged = try await index("new.txt")
        XCTAssertEqual(staged, "hello  world\n")
    }

    func testRefusesWhenTheFileChangedSince() async throws {
        try fixture.commit("base", file: "f.txt", contents: base)
        try fixture.write("f.txt", edited)
        let file = try await shown(.unstaged)
        try fixture.write("f.txt", edited + "more\n")
        do {
            try await fixture.worktree.apply(lines: [0: changes(in: file.hunks[0], "f", "F")], of: file, in: .unstaged, .stage)
            XCTFail("applied")
        } catch is LinePatchMismatch {}
        let staged = try await index()
        XCTAssertEqual(staged, base)
    }

    /// The hunk only adds a line, so nothing but its context tells git that the index moved on.
    func testRefusesAHunkWhenTheIndexChangedSince() async throws {
        let shownLines = "a\nb\nc\nd\ne\nf\ng\nh\n"
        try fixture.commit("base", file: "f.txt", contents: shownLines)
        let edited = "a\nb\nc\nd\nNEW\n  e\nf\ng\nh\n"
        try fixture.write("f.txt", edited)
        let file = try await shown(.unstaged)
        let moved = "x1\nx2\nx3\nx4\n" + shownLines
        try fixture.write("f.txt", moved)
        try fixture.git("add", "f.txt")
        try fixture.write("f.txt", edited)

        do {
            try await fixture.worktree.apply(file.hunks[0], of: file, .stage)
            XCTFail("applied")
        } catch is LinePatchMismatch {}

        let staged = try await index()
        XCTAssertEqual(staged, moved)
    }
}

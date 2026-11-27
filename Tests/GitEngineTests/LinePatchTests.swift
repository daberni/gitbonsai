import XCTest
@testable import GitEngine

/// Stages, unstages and discards selected lines against real repositories and checks what ends up in the index and the working tree.
final class LinePatchTests: XCTestCase {
    private var fixture: FixtureRepo!

    override func setUpWithError() throws {
        fixture = try FixtureRepo(name: "lines")
    }

    override func tearDown() {
        fixture.remove()
    }

    private func lines(_ count: Int, changing changes: [Int: String] = [:]) -> String {
        (1...count).map { changes[$0] ?? "line \($0)" }.joined(separator: "\n") + "\n"
    }

    private func indexContent(_ path: String) throws -> String {
        try fixture.git("show", ":\(path)")
    }

    private func indexBytes(_ path: String) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: TestGitEnvironment.gitPath)
        process.arguments = ["cat-file", "blob", ":\(path)"]
        process.currentDirectoryURL = fixture.url
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }

    private func workingContent(_ path: String) throws -> String {
        try String(contentsOf: fixture.url.appendingPathComponent(path), encoding: .utf8)
    }

    /// Indices of the hunk's lines whose text is one of `texts` and whose kind matches.
    private func indices(in hunk: DiffHunk, _ kind: DiffLine.Kind, _ texts: String...) -> IndexSet {
        IndexSet(hunk.lines.indices.filter { hunk.lines[$0].kind == kind && texts.contains(hunk.lines[$0].text) })
    }

    /// Where the last diff was read from, which the line action is applied as.
    private var source: DiffSource = .unstaged

    private func diff(_ path: String, _ source: DiffSource, originalPath: String? = nil) async throws -> FileDiff {
        self.source = source
        return try await XCTUnwrapAsync(await fixture.repository.diff(of: path, originalPath: originalPath, in: source))
    }

    func testStagesPartOfOneHunkWithAddedAndRemovedLinesMixed() async throws {
        try fixture.commit("base", file: "f.txt", contents: lines(10))
        try fixture.write("f.txt", lines(10, changing: [3: "three", 4: "four"]))
        let file = try await diff("f.txt", .unstaged)
        let hunk = file.hunks[0]
        let selected = indices(in: hunk, .removed, "line 3").union(indices(in: hunk, .added, "three"))

        try await fixture.repository.apply(lines: [0: selected], of: file, in: source, .stage)

        XCTAssertEqual(try indexContent("f.txt") + "\n", lines(10, changing: [3: "three"]))
        let unstaged = try await diff("f.txt", .unstaged)
        XCTAssertEqual(unstaged.stat, DiffStat(added: 1, removed: 1))
        XCTAssertEqual(unstaged.hunks[0].lines.first { $0.kind == .added }?.text, "four")
    }

    func testStagesLinesAcrossHunks() async throws {
        try fixture.commit("base", file: "f.txt", contents: lines(30))
        try fixture.write("f.txt", lines(30, changing: [2: "two", 3: "three", 25: "twenty-five", 26: "twenty-six"]))
        let file = try await diff("f.txt", .unstaged)
        XCTAssertEqual(file.hunks.count, 2)
        let first = indices(in: file.hunks[0], .removed, "line 2").union(indices(in: file.hunks[0], .added, "two"))
        let second = indices(in: file.hunks[1], .removed, "line 26").union(indices(in: file.hunks[1], .added, "twenty-six"))

        try await fixture.repository.apply(lines: [0: first, 1: second], of: file, in: source, .stage)

        XCTAssertEqual(try indexContent("f.txt") + "\n", lines(30, changing: [2: "two", 26: "twenty-six"]))
    }

    func testStagesOneOfSeveralAddedLines() async throws {
        try fixture.commit("base", file: "f.txt", contents: lines(5))
        try fixture.write("f.txt", "line 1\nline 2\nnew a\nnew b\nnew c\nline 3\nline 4\nline 5\n")
        let file = try await diff("f.txt", .unstaged)

        try await fixture.repository.apply(lines: [0: indices(in: file.hunks[0], .added, "new b")], of: file, in: source, .stage)

        XCTAssertEqual(try indexContent("f.txt"), "line 1\nline 2\nnew b\nline 3\nline 4\nline 5")
    }

    func testStagesOneOfSeveralRemovedLines() async throws {
        try fixture.commit("base", file: "f.txt", contents: lines(6))
        try fixture.write("f.txt", "line 1\nline 5\nline 6\n")
        let file = try await diff("f.txt", .unstaged)

        try await fixture.repository.apply(lines: [0: indices(in: file.hunks[0], .removed, "line 3")], of: file, in: source, .stage)

        XCTAssertEqual(try indexContent("f.txt"), "line 1\nline 2\nline 4\nline 5\nline 6")
    }

    func testContextLinesAloneDoNothing() async throws {
        try fixture.commit("base", file: "f.txt", contents: lines(6))
        try fixture.write("f.txt", lines(6, changing: [3: "three"]))
        let file = try await diff("f.txt", .unstaged)

        try await fixture.repository.apply(lines: [0: indices(in: file.hunks[0], .context, "line 1", "line 2")], of: file, in: source, .stage)

        XCTAssertEqual(try fixture.git("diff", "--cached"), "")
    }

    func testUnstagesSelectedLines() async throws {
        try fixture.commit("base", file: "f.txt", contents: lines(10))
        try fixture.write("f.txt", lines(10, changing: [3: "three", 4: "four"]))
        try fixture.git("add", "f.txt")
        let file = try await diff("f.txt", .staged)
        let hunk = file.hunks[0]

        try await fixture.repository.apply(lines: [0: indices(in: hunk, .removed, "line 4").union(indices(in: hunk, .added, "four"))], of: file, in: source, .unstage)

        XCTAssertEqual(try indexContent("f.txt") + "\n", lines(10, changing: [3: "three"]))
        XCTAssertEqual(try workingContent("f.txt"), lines(10, changing: [3: "three", 4: "four"]))
    }

    func testUnstagesOneAddedLineAndOneRemovedLine() async throws {
        try fixture.commit("base", file: "f.txt", contents: lines(6))
        try fixture.write("f.txt", "line 1\nnew a\nnew b\nline 4\nline 5\nline 6\n")
        try fixture.git("add", "f.txt")
        let file = try await diff("f.txt", .staged)
        let hunk = file.hunks[0]

        try await fixture.repository.apply(lines: [0: indices(in: hunk, .added, "new a").union(indices(in: hunk, .removed, "line 3"))], of: file, in: source, .unstage)

        XCTAssertEqual(try indexContent("f.txt"), "line 1\nline 3\nnew b\nline 4\nline 5\nline 6")
    }

    func testDiscardsSelectedLinesAndKeepsTheIndex() async throws {
        try fixture.commit("base", file: "f.txt", contents: lines(10))
        try fixture.write("f.txt", lines(10, changing: [3: "three", 4: "four"]))
        let file = try await diff("f.txt", .unstaged)
        let hunk = file.hunks[0]

        try await fixture.repository.apply(lines: [0: indices(in: hunk, .removed, "line 3").union(indices(in: hunk, .added, "three"))], of: file, in: source, .discard)

        XCTAssertEqual(try workingContent("f.txt"), lines(10, changing: [4: "four"]))
        XCTAssertEqual(try fixture.git("diff", "--cached"), "")
    }

    func testStagesALineAddedAfterALastLineWithoutNewline() async throws {
        try fixture.commit("base", file: "f.txt", contents: "a\nb")
        try fixture.write("f.txt", "a\nb\nc")
        let file = try await diff("f.txt", .unstaged)

        try await fixture.repository.apply(lines: [0: indices(in: file.hunks[0], .added, "c")], of: file, in: source, .stage)

        XCTAssertEqual(try indexBytes("f.txt"), Data("a\nb\nc".utf8))
    }

    func testStagesAChangedLastLineWithoutNewlineAndLeavesTheOtherChange() async throws {
        try fixture.commit("base", file: "f.txt", contents: "a\nb\nc\nd")
        try fixture.write("f.txt", "a\nB\nc\nD")
        let file = try await diff("f.txt", .unstaged)
        let hunk = file.hunks[0]

        try await fixture.repository.apply(lines: [0: indices(in: hunk, .removed, "d").union(indices(in: hunk, .added, "D"))], of: file, in: source, .stage)

        XCTAssertEqual(try indexBytes("f.txt"), Data("a\nb\nc\nD".utf8))
    }

    func testKeepsCarriageReturnsAndOtherEncodings() async throws {
        let base = Data("one\r\ntwo\r\nthree\r\n".utf8) + Data([0x63, 0x61, 0x66, 0xE9, 0x0A])
        try base.write(to: fixture.url.appendingPathComponent("f.txt"))
        try fixture.git("add", "f.txt")
        try fixture.git("commit", "-q", "-m", "base")
        let changed = Data("ONE\r\ntwo\r\nTHREE\r\n".utf8) + Data([0x43, 0x41, 0x46, 0xC9, 0x0A])
        try changed.write(to: fixture.url.appendingPathComponent("f.txt"))
        let file = try await diff("f.txt", .unstaged)
        let hunk = file.hunks[0]
        // Latin-1 é decodes to the replacement character; the last pair of lines is the third change.
        let changedLines = hunk.lines.indices.filter { hunk.lines[$0].kind != .context }
        let lastRemoved = changedLines.filter { hunk.lines[$0].kind == .removed }.last!
        let lastAdded = changedLines.filter { hunk.lines[$0].kind == .added }.last!
        let selected = indices(in: hunk, .removed, "one").union(indices(in: hunk, .added, "ONE")).union([lastRemoved, lastAdded])

        try await fixture.repository.apply(lines: [0: selected], of: file, in: source, .stage)

        XCTAssertEqual(try indexBytes("f.txt"), Data("ONE\r\ntwo\r\nthree\r\n".utf8) + Data([0x43, 0x41, 0x46, 0xC9, 0x0A]))
    }

    func testStagesPartOfAnUntrackedFile() async throws {
        try fixture.commit("base", file: "keep.txt", contents: "keep\n")
        try fixture.write("new.txt", "a\nb\nc\n")
        let file = try await diff("new.txt", .untracked)

        try await fixture.repository.apply(lines: [0: indices(in: file.hunks[0], .added, "a", "c")], of: file, in: source, .stage)

        XCTAssertEqual(try indexContent("new.txt"), "a\nc")
        XCTAssertEqual(try workingContent("new.txt"), "a\nb\nc\n")
    }

    func testDiscardsPartOfAnUntrackedFile() async throws {
        try fixture.commit("base", file: "keep.txt", contents: "keep\n")
        try fixture.write("new.txt", "a\nb\nc\n")
        let file = try await diff("new.txt", .untracked)

        try await fixture.repository.apply(lines: [0: indices(in: file.hunks[0], .added, "b")], of: file, in: source, .discard)

        XCTAssertEqual(try workingContent("new.txt"), "a\nc\n")
    }

    func testUnstagesPartOfANewFile() async throws {
        try fixture.commit("base", file: "keep.txt", contents: "keep\n")
        try fixture.write("new.txt", "a\nb\nc\n")
        try fixture.git("add", "new.txt")
        let file = try await diff("new.txt", .staged)

        try await fixture.repository.apply(lines: [0: indices(in: file.hunks[0], .added, "b")], of: file, in: source, .unstage)

        XCTAssertEqual(try indexContent("new.txt"), "a\nc")
    }

    func testStagesPartOfADeletedFile() async throws {
        try fixture.commit("base", file: "gone.txt", contents: "a\nb\nc\n")
        try FileManager.default.removeItem(at: fixture.url.appendingPathComponent("gone.txt"))
        let file = try await diff("gone.txt", .unstaged)
        XCTAssertTrue(file.isDeleted)

        try await fixture.repository.apply(lines: [0: indices(in: file.hunks[0], .removed, "b")], of: file, in: source, .stage)

        XCTAssertEqual(try indexContent("gone.txt"), "a\nc")
    }

    func testUnstagesPartOfARenamedFile() async throws {
        try fixture.commit("base", file: "old.txt", contents: lines(10))
        try fixture.git("mv", "old.txt", "new.txt")
        try fixture.write("new.txt", lines(10, changing: [2: "two", 9: "nine"]))
        try fixture.git("add", "new.txt")
        let file = try await diff("new.txt", .staged, originalPath: "old.txt")
        XCTAssertEqual(file.change, .renamed)
        let hunk = file.hunks[0]

        try await fixture.repository.apply(lines: [0: indices(in: hunk, .removed, "line 9").union(indices(in: hunk, .added, "nine"))], of: file, in: source, .unstage)

        XCTAssertEqual(try indexContent("new.txt") + "\n", lines(10, changing: [2: "two"]))
    }

    func testRefusesWhenTheFileChangedSinceTheDiffWasRead() async throws {
        try fixture.commit("base", file: "f.txt", contents: lines(6))
        try fixture.write("f.txt", lines(6, changing: [3: "three"]))
        let file = try await diff("f.txt", .unstaged)
        try fixture.write("f.txt", lines(6, changing: [3: "drei"]))

        do {
            try await fixture.repository.apply(lines: [0: indices(in: file.hunks[0], .added, "three")], of: file, in: source, .stage)
            XCTFail("applied a stale selection")
        } catch is LinePatchMismatch {}
        XCTAssertEqual(try fixture.git("diff", "--cached"), "")
    }
}

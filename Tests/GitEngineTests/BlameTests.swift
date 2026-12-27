import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

final class BlameTests: XCTestCase {
    private func commits(_ blame: Blame) -> [ObjectName?] { blame.lines.map { blame.origins[$0.origin].commit } }

    func testLinesNameTheirCommitAcrossARename() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.configureHostile()
        let added = try fixture.commit("add", file: "alt.txt", contents: "one\ntwo\nthree\nfour\nfive\n")
        try fixture.git("mv", "alt.txt", "neu \"ü\"\t.txt")
        let renamed = try fixture.commit("rename", file: "neu \"ü\"\t.txt", contents: "one\ntwo\nTHREE\nfour\nfive\n")

        let blame = try await fixture.worktree.blame("neu \"ü\"\t.txt", at: .commit(renamed))

        XCTAssertEqual(blame.lines.map(\.text), ["one", "two", "THREE", "four", "five"])
        XCTAssertEqual(commits(blame), [added, added, renamed, added, added])
        XCTAssertEqual(blame.lines.map(\.originalNumber), [1, 2, 3, 4, 5])
        let old = try XCTUnwrap(blame.origins.first { $0.commit == added })
        XCTAssertEqual(old.path, "alt.txt")
        XCTAssertNil(old.previous)
        XCTAssertEqual(old.authorName, "Fixture")
        XCTAssertEqual(old.authorEmail, "fixture@example.com")
        XCTAssertEqual(old.authorDate, Date(timeIntervalSince1970: 1704110400))
        XCTAssertEqual(old.subject, "add")
        let new = try XCTUnwrap(blame.origins.first { $0.commit == renamed })
        XCTAssertEqual(new.path, "neu \"ü\"\t.txt")
        XCTAssertEqual(new.previous, Blame.Version(commit: added, path: "alt.txt"))
    }

    func testStagedAndUnstagedLinesAreNotCommitted() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let added = try fixture.commit("add", file: "a.txt", contents: "one\n")
        try fixture.write("a.txt", "one\nstaged\n")
        try fixture.git("add", "-A")
        try fixture.write("a.txt", "one\nstaged\nunstaged\n")

        let workingTree = try await fixture.worktree.blame("a.txt", at: .workingTree)

        XCTAssertEqual(workingTree.lines.map(\.text), ["one", "staged", "unstaged"])
        XCTAssertEqual(commits(workingTree), [added, nil, nil])
        XCTAssertEqual(workingTree.origins.last?.previous, Blame.Version(commit: added, path: "a.txt"))
    }

    func testMergeKeepsTheLinesOfBothSides() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let base = try fixture.commit("base", file: "a.txt", contents: "1\n2\n3\n4\n5\n6\n7\n")
        try fixture.git("checkout", "-q", "-b", "side")
        let side = try fixture.commit("side", file: "a.txt", contents: "side\n2\n3\n4\n5\n6\n7\n")
        try fixture.git("checkout", "-q", "main")
        let main = try fixture.commit("main", file: "a.txt", contents: "1\n2\n3\n4\n5\n6\nmain\n")
        try fixture.git("merge", "-q", "-m", "merge", "side")

        let blame = try await fixture.worktree.blame("a.txt", at: .commit(try fixture.objectName("HEAD")))

        XCTAssertEqual(commits(blame), [side, base, base, base, base, base, main])
    }

    func testEmptyFileMissingNewlineCarriageReturnsAndBinary() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.write("empty.txt", "")
        try fixture.write("open.txt", "one\r\n\ttwo")
        try fixture.write("binary.dat", "a\0b\nc")
        let commit = try fixture.commit("add")

        let empty = try await fixture.worktree.blame("empty.txt", at: .commit(commit))
        let open = try await fixture.worktree.blame("open.txt", at: .commit(commit))
        let binary = try await fixture.worktree.blame("binary.dat", at: .commit(commit))

        XCTAssertEqual(empty.lines, [])
        XCTAssertEqual(open.lines.map(\.text), ["one", "\ttwo"])
        XCTAssertEqual(open.lines.map(\.carriageReturn), [true, false])
        XCTAssertEqual(binary.lines.map(\.text), ["a\0b", "c"])
    }

    func testAFileGitCannotBlameIsAnError() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let before = try fixture.commit("before")
        try fixture.commit("add", file: "a.txt")
        try fixture.write("untracked.txt", "x\n")
        for (path, target) in [("a.txt", BlameTarget.commit(before)), ("untracked.txt", .workingTree)] {
            do {
                _ = try await fixture.worktree.blame(path, at: target)
                XCTFail("a failed read must not look like an empty file: \(path) at \(target)")
            } catch is GitError {}
        }
    }

    /// Written by hand after git's format: a commit whose lines come from two paths repeats the paths, but not the author.
    func testACommitWithTwoPathsGivesTwoOrigins() {
        let id = String(repeating: "a", count: 40)
        let parent = String(repeating: "b", count: 40)
        let author = "author A\nauthor-mail <a@x>\nauthor-time 5\nauthor-tz +0100\nsummary s\n"
        let output = "\(id) 1 1 1\n\(author)previous \(parent) x y.txt\nfilename x y.txt\n\tone\n\(id) 1 2 1\nfilename z.txt\n\ttwo\n"

        let blame = BlameParser.parse(Data(output.utf8))

        XCTAssertEqual(blame.origins.map(\.path), ["x y.txt", "z.txt"])
        XCTAssertEqual(blame.origins.map(\.authorName), ["A", "A"])
        XCTAssertEqual(blame.origins.map(\.previous), [Blame.Version(commit: ObjectName(parent), path: "x y.txt"), nil])
        XCTAssertEqual(blame.lines.map(\.origin), [0, 1])
    }

    func testQuotedPathsReadAsGitWroteThem() {
        XCTAssertEqual(QuotedPath.unquoted(Data(#"plain "x".txt"#.utf8)), #"plain "x".txt"#)
        XCTAssertEqual(QuotedPath.unquoted(Data(#""a\"b\\c\td\303\274\001""#.utf8)), "a\"b\\c\tdü\u{1}")
    }
}

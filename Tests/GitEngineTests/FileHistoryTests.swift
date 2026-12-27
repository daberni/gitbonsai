import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

final class FileHistoryTests: XCTestCase {
    private let six = "one\ntwo\nthree\nfour\nfive\nsix\n"

    private func history(_ path: String, upTo revision: Revision = .head, in fixture: FixtureRepo) async throws -> [FileRevision] {
        var revisions: [FileRevision] = []
        for try await revision in fixture.worktree.fileHistory(of: path, upTo: revision) { revisions.append(revision) }
        return revisions
    }

    func testFollowsARenameToAUnicodePath() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.configureHostile()
        let added = try fixture.commit("add", file: "alt.txt", contents: six)
        try fixture.commit("other", file: "other.txt")
        try fixture.git("mv", "alt.txt", "neu \"ü\".txt")
        let renamed = try fixture.commit("rename", file: "neu \"ü\".txt", contents: six.replacingOccurrences(of: "one", with: "ONE"))
        let edited = try fixture.commit("edit\n\nM a.txt looks like a status", file: "neu \"ü\".txt", contents: "ONE\ntwo\n")

        let revisions = try await history("neu \"ü\".txt", in: fixture)

        XCTAssertEqual(revisions.map(\.commit.id), [edited, renamed, added])
        XCTAssertEqual(revisions.map(\.file), [
            ChangedFile(path: "neu \"ü\".txt", originalPath: nil, state: .modified),
            ChangedFile(path: "neu \"ü\".txt", originalPath: "alt.txt", state: .renamed),
            ChangedFile(path: "alt.txt", originalPath: nil, state: .added),
        ])
    }

    /// The deletion is the newest change; from a commit before it the history ends there.
    func testFileDeletedLater() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let added = try fixture.commit("add", file: "gone.txt", contents: six)
        try fixture.git("rm", "-q", "gone.txt")
        let deleted = try fixture.commit("delete", file: "other.txt")

        let whole = try await history("gone.txt", in: fixture)
        let before = try await history("gone.txt", upTo: added.revision, in: fixture)

        XCTAssertEqual(whole.map(\.commit.id), [deleted, added])
        XCTAssertEqual(whole.map(\.file.state), [.deleted, .added])
        XCTAssertEqual(before.map(\.commit.id), [added])
    }

    /// git goes on with the commits of the file that had the name before.
    func testANewFileDoesNotInheritTheHistoryOfTheOneMovedAway() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("add", file: "a.txt", contents: six)
        try fixture.git("mv", "a.txt", "b.txt")
        try fixture.git("commit", "-q", "-m", "move away")
        let new = try fixture.commit("new", file: "a.txt", contents: "something else\n")
        let edited = try fixture.commit("edit", file: "a.txt", contents: "something new\n")

        let revisions = try await history("a.txt", in: fixture)

        XCTAssertEqual(revisions.map(\.commit.id), [edited, new])
    }

    func testARestoredFileKeepsItsHistory() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let added = try fixture.commit("add", file: "a.txt", contents: six)
        try fixture.git("rm", "-q", "a.txt")
        let deleted = try fixture.commit("delete", file: "other.txt")
        let restored = try fixture.commit("restore", file: "a.txt", contents: six)

        let revisions = try await history("a.txt", in: fixture)

        XCTAssertEqual(revisions.map(\.commit.id), [restored, deleted, added])
    }

    /// A merge that settled a conflict changed the file; one that took it as a parent had it did not.
    func testListsOnlyMergesThatChangedTheFile() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let base = try fixture.commit("base", file: "a.txt", contents: six)
        try fixture.git("checkout", "-q", "-b", "side")
        let side = try fixture.commit("side", file: "a.txt", contents: six.replacingOccurrences(of: "one", with: "side"))
        try fixture.git("checkout", "-q", "main")
        let main = try fixture.commit("main", file: "a.txt", contents: six.replacingOccurrences(of: "one", with: "main"))
        XCTAssertThrowsError(try fixture.git("merge", "-q", "side"))
        let resolved = try fixture.commit("resolve", file: "a.txt", contents: six.replacingOccurrences(of: "one", with: "both"))
        try fixture.git("checkout", "-q", "-b", "elsewhere")
        try fixture.commit("elsewhere", file: "b.txt")
        try fixture.git("checkout", "-q", "main")
        try fixture.commit("more", file: "c.txt")
        try fixture.git("merge", "-q", "-m", "clean merge", "elsewhere")

        let revisions = try await history("a.txt", in: fixture)

        XCTAssertEqual(revisions.first?.commit.id, resolved)
        XCTAssertEqual(revisions.first?.commit.parents, [main, side])
        XCTAssertEqual(revisions.first?.file, ChangedFile(path: "a.txt", originalPath: nil, state: .modified))
        XCTAssertEqual(Set(revisions.map(\.commit.id)), [resolved, main, side, base])
        XCTAssertEqual(revisions.count, 4)
    }

    /// Another file took the old name after the rename and was renamed as well; neither is the file asked for.
    func testCurrentPathFollowsTheFileNotItsName() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let added = try fixture.commit("add", file: "a.txt", contents: six)
        try fixture.git("mv", "a.txt", "b.txt")
        try fixture.git("commit", "-q", "-m", "rename")
        let reused = try fixture.commit("another file", file: "a.txt", contents: "7\n8\n9\n10\n11\n")
        try fixture.git("mv", "b.txt", "ü.txt")
        try fixture.git("commit", "-q", "-m", "rename again")
        try fixture.git("mv", "a.txt", "c.txt")
        try fixture.git("commit", "-q", "-m", "rename the other file")
        try fixture.commit("the name once more", file: "a.txt", contents: "12\n13\n")

        let first = try await fixture.worktree.currentPath(of: "a.txt", at: added)
        let second = try await fixture.worktree.currentPath(of: "a.txt", at: reused)

        XCTAssertEqual(first, "ü.txt")
        XCTAssertEqual(second, "c.txt")
    }

    func testCurrentPathOutsideTheHistoryOfHead() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let base = try fixture.commit("base", file: "a.txt", contents: six)
        try fixture.git("checkout", "-q", "-b", "side")
        let side = try fixture.commit("side", file: "a.txt")
        try fixture.git("checkout", "-q", "main")

        let elsewhere = try await fixture.worktree.currentPath(of: "a.txt", at: side)
        let atHead = try await fixture.worktree.currentPath(of: "a.txt", at: base)

        XCTAssertNil(elsewhere)
        XCTAssertEqual(atHead, "a.txt")
    }

    func testPathWithPatternCharactersNamesOneFile() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("match", file: "a.txt")
        let literal = try fixture.commit("literal", file: ":(x)[a]*.txt")

        let revisions = try await history(":(x)[a]*.txt", in: fixture)

        XCTAssertEqual(revisions.map(\.commit.id), [literal])
    }

    func testNoCommitsAndUnknownRevision() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let unborn = try await history("a.txt", in: fixture)
        XCTAssertEqual(unborn, [])
        try fixture.commit("add", file: "a.txt")
        do {
            _ = try await history("a.txt", upTo: "missing", in: fixture)
            XCTFail("a failed read must not look like a file without history")
        } catch let error as GitError {
            XCTAssertNotEqual(error.exitCode, 0)
        }
    }

    /// However the stream is cut, the same revisions come out.
    func testParserTakesChunksOfAnySize() throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("add", file: "a.txt", contents: six)
        try fixture.git("mv", "a.txt", "ü.txt")
        try fixture.git("commit", "-q", "-m", "rename")
        let output = try fixture.git("log", "--follow", "-c", "-M", "--name-status", "-z", LogFormat.formatArgument, "--", "ü.txt")
        var parser = FileHistoryParser()
        let revisions = Data(output.utf8).flatMap { parser.feed(Data([$0])) }
        XCTAssertEqual(revisions.map(\.file.path), ["ü.txt", "a.txt"])
        XCTAssertEqual(revisions.map(\.commit.subject), ["rename", "add"])
    }
}

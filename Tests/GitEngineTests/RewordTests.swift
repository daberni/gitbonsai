import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

final class RewordTests: XCTestCase {
    /// main: base - a - b - c, each commit adding its own file.
    private func fixture() throws -> FixtureRepo {
        let fixture = try FixtureRepo(name: "reword")
        for name in ["base", "a", "b", "c"] { try fixture.commit(name, file: "\(name).txt") }
        return fixture
    }

    private func status(_ fixture: FixtureRepo) throws -> String {
        try fixture.git("status", "--porcelain=v1")
    }

    func testAmendHeadMessageKeepsChangesStagedAndOutOfTheCommit() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let repo = fixture.worktree
        let before = try fixture.objectName("HEAD")
        let tree = try fixture.objectName("HEAD^{tree}")
        try fixture.write("staged.txt", "staged\n")
        try fixture.git("add", "staged.txt")
        try fixture.write("c.txt", "changed, not staged\n")

        let message = "Größe prüfen – 日本語 ✓\n\n# keine Kommentarzeile\nZweite Zeile 🌱"
        let after = try await repo.amendMessage(message, of: before)

        XCTAssertEqual(try fixture.objectName("HEAD"), after)
        XCTAssertNotEqual(after, before)
        XCTAssertEqual(try fixture.git("log", "-1", "--format=%B"), message)
        XCTAssertEqual(try fixture.objectName("HEAD^{tree}"), tree, "the staged file stays out of the commit")
        XCTAssertEqual(try status(fixture), " M c.txt\nA  staged.txt")
    }

    func testAmendHeadMessageRefusesToAmendCommitMadeSincePlanning() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let worktree = fixture.worktree
        let original = try fixture.objectName("HEAD")
        let newer = try fixture.commit("external commit", file: "external.txt")

        do {
            _ = try await worktree.amendMessage("c reworded", of: original)
            XCTFail("The reword should refuse to amend the newer commit")
        } catch is GitError { }
        XCTAssertEqual(try fixture.objectName("HEAD"), newer)
        XCTAssertEqual(try fixture.git("log", "-1", "--format=%s"), "external commit")
    }

    func testOlderCommitIsRewordedAndFoundBelowTheReplayedOnes() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let repo = fixture.worktree
        let a = try fixture.objectName("HEAD~2")
        try fixture.write("staged.txt", "staged\n")
        try fixture.git("add", "staged.txt")
        try fixture.write("c.txt", "changed, not staged\n")

        let message = "a – überarbeitet\n\nmit Text"
        var plan = try await repo.singleStepPlan(.reword(message), commit: a)
        XCTAssertEqual(plan.steps.count, 3)
        plan.autostash = true
        let outcome = try await repo.startInteractiveRebase(plan)

        let rewritten = try fixture.objectName("HEAD~2")
        XCTAssertEqual(outcome, .finished(firstCommit: rewritten))
        XCTAssertEqual(try fixture.git("log", "-1", "--format=%B", rewritten), "a – überarbeitet\n\nmit Text")
        XCTAssertEqual(try fixture.git("log", "--reverse", "--format=%s", "HEAD~3..HEAD"), "a – überarbeitet\nb\nc")
        XCTAssertEqual(try status(fixture), " M c.txt\nA  staged.txt", "the autostash brings the changes back with what was staged")
    }
}

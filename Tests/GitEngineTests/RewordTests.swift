import XCTest
@testable import GitEngine
import GitBonsaiTestSupport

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

    func testHeadWithStagedChangesKeepsThemStagedAndOutOfTheCommit() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let repo = fixture.worktree
        let before = try fixture.objectName("HEAD")
        let tree = try fixture.objectName("HEAD^{tree}")
        try fixture.write("staged.txt", "staged\n")
        try fixture.git("add", "staged.txt")
        try fixture.write("c.txt", "changed, not staged\n")

        let plan = try await repo.singleStepPlan(.reword(""), commit: before)
        XCTAssertTrue(plan.rewordsHeadAlone)
        let message = "Größe prüfen – 日本語 ✓\n\n# keine Kommentarzeile\nZweite Zeile 🌱"
        let outcome = try await repo.reword(plan, message: message)

        let after = try fixture.objectName("HEAD")
        XCTAssertEqual(outcome, .finished(firstCommit: after))
        XCTAssertNotEqual(after, before)
        XCTAssertEqual(try fixture.git("log", "-1", "--format=%B"), message)
        XCTAssertEqual(try fixture.objectName("HEAD^{tree}"), tree, "the staged file stays out of the commit")
        XCTAssertEqual(try status(fixture), " M c.txt\nA  staged.txt")

        let lastUndo = await repo.lastRebaseUndo()
        let undo = try XCTUnwrap(lastUndo, "the amend can be undone from the status line")
        XCTAssertEqual(undo.before, before)
        XCTAssertEqual(undo.after, after)
        try await repo.undo(.rebase(undo))
        XCTAssertEqual(try fixture.objectName("HEAD"), before)
        // `git reset --keep` keeps the files but not what was staged: the new file is untracked again.
        XCTAssertEqual(try status(fixture), " M c.txt\n?? staged.txt")
    }

    func testHeadWithAnotherBranchOnItRewordsThroughTheRebaseAndMovesTheBranch() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let repo = fixture.worktree
        let head = try fixture.objectName("HEAD")
        try fixture.git("branch", "stacked")

        let plan = try await repo.singleStepPlan(.reword(""), commit: head)
        XCTAssertFalse(plan.rewordsHeadAlone, "an amend would leave stacked on the old commit")
        let outcome = try await repo.reword(plan, message: "c reworded")

        let after = try fixture.objectName("HEAD")
        XCTAssertEqual(outcome, .finished(firstCommit: after))
        XCTAssertEqual(try fixture.objectName("stacked"), after)
    }

    func testOlderCommitIsRewordedAndFoundBelowTheReplayedOnes() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let repo = fixture.worktree
        let a = try fixture.objectName("HEAD~2")
        try fixture.write("staged.txt", "staged\n")
        try fixture.git("add", "staged.txt")
        try fixture.write("c.txt", "changed, not staged\n")

        var plan = try await repo.singleStepPlan(.reword(""), commit: a)
        XCTAssertFalse(plan.rewordsHeadAlone)
        XCTAssertEqual(plan.steps.count, 3)
        plan.autostash = true
        let outcome = try await repo.reword(plan, message: "a – überarbeitet\n\nmit Text")

        let rewritten = try fixture.objectName("HEAD~2")
        XCTAssertEqual(outcome, .finished(firstCommit: rewritten))
        XCTAssertEqual(try fixture.git("log", "-1", "--format=%B", rewritten), "a – überarbeitet\n\nmit Text")
        XCTAssertEqual(try fixture.git("log", "--reverse", "--format=%s", "HEAD~3..HEAD"), "a – überarbeitet\nb\nc")
        XCTAssertEqual(try status(fixture), " M c.txt\nA  staged.txt", "the autostash brings the changes back with what was staged")
    }
}

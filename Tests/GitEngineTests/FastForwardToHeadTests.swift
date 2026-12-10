import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

/// Moving another local branch forward to HEAD without checking it out: as a ref when no worktree has it, inside the worktree that has it otherwise.
final class FastForwardToHeadTests: XCTestCase {
    /// main has base ← second checked out; `behind` stays at base.
    private func makeRepo() throws -> (repo: FixtureRepo, base: ObjectName, head: ObjectName) {
        let repo = try FixtureRepo()
        let base = try repo.commit("base")
        try repo.git("branch", "behind")
        let head = try repo.commit("second", file: "second.txt")
        return (repo, base, head)
    }

    func testFastForwardsABranchCheckedOutNowhereAsARef() async throws {
        let (repo, _, head) = try makeRepo()
        defer { repo.remove() }

        let result = try await repo.worktree.repository.fastForward(.localBranch("behind"), to: head.revision)

        XCTAssertEqual(result.outcome, .fastForwarded(commits: 1))
        XCTAssertEqual(result.commandLine, "git fetch --no-write-fetch-head . \(head):refs/heads/behind")
        XCTAssertEqual(try repo.objectName("refs/heads/behind"), head)
        XCTAssertEqual(try repo.git("symbolic-ref", "--short", "HEAD"), "main")
    }

    func testIntegratesInsideTheWorktreeThatHasTheBranchCheckedOut() async throws {
        let (repo, _, head) = try makeRepo()
        defer { repo.remove() }
        let worktree = repo.path + "-behind"
        try repo.git("worktree", "add", "-q", worktree, "behind")
        defer { try? FileManager.default.removeItem(atPath: worktree) }

        let found = try await repo.worktree.repository.worktree(checkingOut: .localBranch("behind"))
        let owner = try XCTUnwrap(found)
        let result = try await owner.integrate(head.revision, mode: .fastForwardOnly)

        XCTAssertEqual(result.outcome, .fastForwarded(commits: 1))
        XCTAssertEqual(try FixtureRepo(existing: URL(fileURLWithPath: worktree)).objectName("HEAD"), head)
        // The worktree's files moved with the branch, which a bare ref update would not do.
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktree + "/second.txt"))
    }

    func testADivergedBranchIsReportedAndLeftAlone() async throws {
        let (repo, base, head) = try makeRepo()
        defer { repo.remove() }
        try repo.git("switch", "-q", "behind")
        let own = try repo.commit("own", file: "own.txt")
        try repo.git("switch", "-q", "main")

        let result = try await repo.worktree.repository.fastForward(.localBranch("behind"), to: head.revision)

        XCTAssertEqual(result.outcome, .diverged(ahead: 1, behind: 1))
        XCTAssertEqual(try repo.objectName("refs/heads/behind"), own)
        XCTAssertNotEqual(own, base)
    }
}

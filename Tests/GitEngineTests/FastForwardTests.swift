import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

/// Integrating another ref or commit into the checked-out branch when only a fast-forward is allowed.
final class FastForwardTests: XCTestCase {
    /// main at `base`, `dev` two commits ahead of it; main checked out.
    private func makeRepo() throws -> (repo: FixtureRepo, base: ObjectName, dev: ObjectName) {
        let repo = try FixtureRepo()
        let base = try repo.commit("base")
        try repo.git("switch", "-q", "-c", "dev")
        try repo.commit("one", file: "one.txt")
        let dev = try repo.commit("two", file: "two.txt")
        try repo.git("switch", "-q", "main")
        return (repo, base, dev)
    }

    func testFastForwardsTheCurrentBranchWithMergeFFOnly() async throws {
        let (repo, _, dev) = try makeRepo()
        defer { repo.remove() }

        let result = try await repo.worktree.integrate("dev", mode: .fastForwardOnly)

        XCTAssertEqual(result.outcome, .fastForwarded(commits: 2))
        XCTAssertEqual(result.commandLine, "git merge --ff-only --autostash dev")
        XCTAssertEqual(try repo.objectName("HEAD"), dev)
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo.path + "/two.txt"))
    }

    func testADivergedBranchIsReportedAndLeftAlone() async throws {
        let (repo, base, _) = try makeRepo()
        defer { repo.remove() }
        let own = try repo.commit("own", file: "own.txt")

        let result = try await repo.worktree.integrate("dev", mode: .fastForwardOnly)

        XCTAssertEqual(result.outcome, .diverged(ahead: 1, behind: 2))
        XCTAssertNil(result.commandLine, "nothing ran")
        XCTAssertEqual(try repo.objectName("HEAD"), own)
        XCTAssertNotEqual(own, base)
    }

    func testATargetTheBranchAlreadyContainsIsUpToDate() async throws {
        let (repo, base, dev) = try makeRepo()
        defer { repo.remove() }
        try repo.git("switch", "-q", "dev")

        let result = try await repo.worktree.integrate(base.revision, mode: .fastForwardOnly)

        XCTAssertEqual(result.outcome, .upToDate(ahead: 2))
        XCTAssertEqual(try repo.objectName("dev"), dev)
    }

    func testFastForwardsToARemoteBranch() async throws {
        let (remote, _, dev) = try makeRepo()
        defer { remote.remove() }
        let local = try FixtureRepo(name: "local")
        defer { local.remove() }
        try local.git("remote", "add", "origin", remote.path)
        try local.git("fetch", "-q", "origin")
        try local.git("reset", "-q", "--hard", "origin/main")

        let result = try await local.worktree.integrate("refs/remotes/origin/dev", mode: .fastForwardOnly)

        XCTAssertEqual(result.commandLine, "git merge --ff-only --autostash refs/remotes/origin/dev")
        XCTAssertEqual(try local.objectName("HEAD"), dev)
    }
}

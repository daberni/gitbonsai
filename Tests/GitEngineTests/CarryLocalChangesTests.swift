import XCTest
@testable import GitEngine

/// Uncommitted changes always come along through a fast-forward or rebase (`--autostash`), as with pull; a conflict on their way back keeps the stash.
final class CarryLocalChangesTests: XCTestCase {
    /// main at `base` with shared.txt; `dev` two commits ahead, adding one.txt and changing the first line of shared.txt; main checked out.
    private func makeRepo() throws -> (repo: FixtureRepo, base: String, dev: String) {
        let repo = try FixtureRepo()
        try repo.write("shared.txt", "base\n\n\n\nend\n")
        let base = try repo.commit("base")
        try repo.git("switch", "-q", "-c", "dev")
        try repo.commit("one", file: "one.txt")
        let dev = try repo.commit("two", file: "shared.txt", contents: "dev\n\n\n\nend\n")
        try repo.git("switch", "-q", "main")
        return (repo, base, dev)
    }

    private func contents(_ repo: FixtureRepo, _ path: String) throws -> String {
        try String(contentsOfFile: repo.path + "/" + path, encoding: .utf8)
    }

    func testFastForwardCarriesChanges() async throws {
        let (repo, _, dev) = try makeRepo()
        defer { repo.remove() }
        try repo.write("file.txt", "local edit\n")
        try repo.git("add", "file.txt")
        try repo.write("untracked.txt", "new\n")

        let result = try await repo.repository.fastForwardCurrentBranch(to: "dev")

        XCTAssertEqual(result.commandLine, "git merge --ff-only --autostash dev")
        XCTAssertFalse(result.localChangesConflicted)
        XCTAssertEqual(try repo.git("rev-parse", "HEAD"), dev)
        XCTAssertEqual(try contents(repo, "file.txt"), "local edit\n")
        XCTAssertEqual(try contents(repo, "untracked.txt"), "new\n")
        // git's autostash brings staged changes back unstaged; nothing is left in the stash list.
        XCTAssertEqual(try repo.git("diff", "HEAD", "--name-only"), "file.txt")
        XCTAssertEqual(try repo.git("stash", "list"), "")
    }

    /// A change on other lines of a file the fast-forward also changes merges on the way back.
    func testChangeElsewhereInATouchedFileMerges() async throws {
        let (repo, _, dev) = try makeRepo()
        defer { repo.remove() }
        try repo.write("shared.txt", "base\n\n\n\nlocal end\n")

        let result = try await repo.repository.fastForwardCurrentBranch(to: "dev")

        XCTAssertFalse(result.localChangesConflicted)
        XCTAssertEqual(try repo.git("rev-parse", "HEAD"), dev)
        XCTAssertEqual(try contents(repo, "shared.txt"), "dev\n\n\n\nlocal end\n")
    }

    /// A change on the same lines conflicts on its way back: the fast-forward stands, the conflicts are in the working tree and the stash `autostash` stays.
    func testConflictOnTheWayBackKeepsTheStash() async throws {
        let (repo, _, dev) = try makeRepo()
        defer { repo.remove() }
        try repo.write("shared.txt", "local\n\n\n\nend\n")

        let result = try await repo.repository.fastForwardCurrentBranch(to: "dev")

        XCTAssertTrue(result.localChangesConflicted)
        XCTAssertEqual(try repo.git("rev-parse", "HEAD"), dev)
        XCTAssertTrue(try repo.git("stash", "list").contains("autostash"))
        XCTAssertTrue(try contents(repo, "shared.txt").contains("<<<<<<<"))
    }

    /// The autostash leaves untracked files alone, so one at a path the fast-forward adds makes git refuse before anything moves.
    func testUntrackedFileInTheWayIsRefused() async throws {
        let (repo, base, _) = try makeRepo()
        defer { repo.remove() }
        try repo.write("one.txt", "mine\n")

        do {
            _ = try await repo.repository.fastForwardCurrentBranch(to: "dev")
            XCTFail("expected git's refusal")
        } catch let error as GitError {
            XCTAssertEqual(GitFailure(output: error.stderr), .localChangesInTheWay(["one.txt"]))
        }
        XCTAssertEqual(try repo.git("rev-parse", "HEAD"), base)
        XCTAssertEqual(try contents(repo, "one.txt"), "mine\n")
    }

    func testRebaseCarriesChanges() async throws {
        let (repo, _, dev) = try makeRepo()
        defer { repo.remove() }
        try repo.commit("own", file: "own.txt")
        try repo.write("file.txt", "local edit\n")
        try repo.write("untracked.txt", "new\n")

        let report = try await repo.repository.rebaseCurrentBranch(onto: "dev")

        XCTAssertFalse(report.localChangesConflicted)
        XCTAssertEqual(try repo.git("rev-parse", "HEAD~1"), dev)
        XCTAssertEqual(try contents(repo, "file.txt"), "local edit\n")
        XCTAssertEqual(try contents(repo, "untracked.txt"), "new\n")
        XCTAssertEqual(try repo.git("stash", "list"), "")
    }

    func testRebaseOntoReportsAConflictOnTheWayBack() async throws {
        let (repo, base, _) = try makeRepo()
        defer { repo.remove() }
        try repo.commit("own", file: "own.txt")
        try repo.write("shared.txt", "local\n\n\n\nend\n")

        let report = try await repo.repository.rebase(onto: "dev", from: base, branch: "main")

        XCTAssertTrue(report.localChangesConflicted)
        XCTAssertTrue(try repo.git("stash", "list").contains("autostash"))
        XCTAssertEqual(try repo.git("diff", "--name-only", "--diff-filter=U"), "shared.txt")
    }
}

import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Menu entries reach their use cases and the app's questions: which entry asks what, and that an unanswered question changes nothing. The decisions themselves are tested in GitBonsaiCoreTests.
@MainActor
final class UseCaseTests: XCTestCase {
    private var fixture: RepositoryFixture!
    private var tab: TabFixture!

    override func setUp() async throws {
        fixture = try RepositoryFixture()
        tab = TabFixture(fixture.repo)
        try await tab.load()
    }

    override func tearDown() async throws {
        tab.context.lifecycle.close()
        fixture.remove()
    }

    private func branchExists(_ name: String) -> Bool {
        (try? fixture.repo.git("rev-parse", "--verify", "-q", "refs/heads/\(name)")) != nil
    }

    private func headSHA() throws -> ObjectName { try fixture.repo.objectName("HEAD") }

    /// Lets an answered action run what it started; nothing it runs may happen after this.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(500)) }

    /// A branch checked out in another worktree only goes together with that worktree, after asking.
    func testDeletingABranchOfAnotherWorktreeAsksAndKeepsBothOnNo() async throws {
        let menu = tab.controller.sidebarMenu(for: .branch(try tab.ref("other")))
        try XCTUnwrap(menu.entry("Delete other…")).run()
        try await waitUntil { !self.tab.prompter.asked.isEmpty }
        try await settle()
        XCTAssertEqual(tab.prompter.asked, ["Delete Branch and Worktree?"])
        XCTAssertTrue(branchExists("other"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.worktreePath))
    }

    /// Only a hard reset over uncommitted changes asks: those changes cannot come back.
    func testHardResetOverChangesAsksAndDoesNothingOnNo() async throws {
        try fixture.repo.write("three.txt", "uncommitted\n")
        await tab.model.loader.refresh()
        let menu = tab.controller.rowMenu(for: fixture.root)
        try XCTUnwrap(menu.entry("Hard – discard changes…")).run()
        try await waitUntil { !self.tab.prompter.asked.isEmpty }
        try await settle()
        XCTAssertEqual(tab.prompter.asked, ["Reset Branch and discard Changes?"])
        XCTAssertEqual(try headSHA(), fixture.head)
        XCTAssertNil(tab.context.repositoryContext.undoOffer)
    }

    /// A soft reset loses nothing, so it runs at once; the status line offers to undo it and names the published commits it rewrites.
    func testSoftResetRunsWithoutAskingAndCanBeUndone() async throws {
        let menu = tab.controller.rowMenu(for: fixture.tagged)
        try XCTUnwrap(menu.entry("Soft – keep changes staged")).run()
        try await waitUntil { (try? self.headSHA()) == self.fixture.tagged && self.tab.context.repositoryContext.undoOffer != nil }
        XCTAssertEqual(tab.prompter.asked, [])
        XCTAssertEqual(tab.context.repositoryContext.undoOffer?.operation, "git reset --soft")
    }

    /// Removing a worktree asks first; without an answer nothing is removed.
    func testRemovingAWorktreeAsksFirst() async throws {
        let other = try XCTUnwrap(tab.model.state.snapshot.worktrees.first { !$0.worktree.isMain })
        try XCTUnwrap(tab.controller.sidebarMenu(for: .worktree(other, isCurrent: false)).entry("Remove…")).run()
        try await waitUntil { !self.tab.prompter.asked.isEmpty }
        try await settle()
        XCTAssertEqual(tab.prompter.asked, ["Remove Worktree?"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.worktreePath))
    }
}

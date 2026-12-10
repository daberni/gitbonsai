import GitBonsaiTestSupport
import System
import Foundation
import XCTest
@testable import GitEngine

final class WorktreeActionsTests: XCTestCase {
    private var fixture: FixtureRepo!
    private var worktree: String { fixture.url.appendingPathComponent("wt").path }

    override func setUpWithError() throws {
        fixture = try FixtureRepo()
        try fixture.commit("one")
    }

    override func tearDown() {
        fixture.remove()
    }

    private func linked() async throws -> Worktree? {
        try await fixture.worktree.repository.worktrees().first { !$0.isMain }
    }

    func testAddWorktreeForExistingBranch() async throws {
        try fixture.git("branch", "topic")

        try await fixture.worktree.repository.addWorktree(at: FilePath(worktree), branch: .localBranch("topic"))

        let added = try await linked()
        XCTAssertEqual(added?.branchName, "topic")
    }

    func testAddWorktreeForBranchCheckedOutElsewhereFails() async throws {
        do {
            try await fixture.worktree.repository.addWorktree(at: FilePath(worktree), branch: .localBranch("main"))
            XCTFail("checked out main twice")
        } catch is GitError {}
        let added = try await linked()
        XCTAssertNil(added)
    }

    func testRemoveCleanWorktree() async throws {
        try fixture.git("worktree", "add", "-q", "--detach", worktree)

        try await fixture.worktree.repository.removeWorktree(at: FilePath(worktree), force: false)

        let remaining = try await linked()
        XCTAssertNil(remaining)
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree))
    }

    func testRemoveDirtyWorktreeNeedsForce() async throws {
        try fixture.git("worktree", "add", "-q", "--detach", worktree)
        try "new\n".write(toFile: worktree + "/untracked.txt", atomically: true, encoding: .utf8)

        do {
            try await fixture.worktree.repository.removeWorktree(at: FilePath(worktree), force: false)
            XCTFail("removed a dirty worktree without force")
        } catch let error as GitError {
            XCTAssertEqual(error.kind, .dirtyWorktree, error.stderr)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktree))

        try await fixture.worktree.repository.removeWorktree(at: FilePath(worktree), force: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree))
    }

    func testLockedWorktreeIsKeptUntilUnlocked() async throws {
        try fixture.git("worktree", "add", "-q", "--detach", worktree)

        try await fixture.worktree.repository.lockWorktree(at: FilePath(worktree), reason: "external disk")
        let locked = try await linked()
        XCTAssertEqual(locked?.isLocked, true)
        XCTAssertEqual(locked?.lockReason, "external disk")

        do {
            try await fixture.worktree.repository.removeWorktree(at: FilePath(worktree), force: true)
            XCTFail("removed a locked worktree")
        } catch let error as GitError {
            XCTAssertNotEqual(error.kind, .dirtyWorktree, error.stderr)
        }

        try await fixture.worktree.repository.unlockWorktree(at: FilePath(worktree))
        let unlocked = try await linked()
        XCTAssertEqual(unlocked?.isLocked, false)
        try await fixture.worktree.repository.removeWorktree(at: FilePath(worktree), force: false)
    }

    func testUnlockOfUnlockedWorktreeFails() async throws {
        try fixture.git("worktree", "add", "-q", "--detach", worktree)

        do {
            try await fixture.worktree.repository.unlockWorktree(at: FilePath(worktree))
            XCTFail("unlocked a worktree that was not locked")
        } catch is GitError {}
    }

    func testForcedRemoveForgetsOneMissingWorktreeAndLeavesOtherMissingOnes() async throws {
        let other = fixture.url.appendingPathComponent("wt-other").path
        try fixture.git("worktree", "add", "-q", "--detach", worktree)
        try fixture.git("worktree", "add", "-q", "--detach", other)
        try FileManager.default.removeItem(atPath: worktree)
        try FileManager.default.removeItem(atPath: other)

        try await fixture.worktree.repository.removeWorktree(at: FilePath(worktree), force: true)

        let paths = try await fixture.worktree.repository.worktrees().filter { !$0.isMain }.map { $0.path.lastComponent!.string }
        XCTAssertEqual(paths, ["wt-other"])
    }

    func testRemovingAMissingLockedWorktreeNeedsTheLockOverridden() async throws {
        try fixture.git("worktree", "add", "-q", "--detach", worktree)
        try fixture.git("worktree", "lock", worktree)
        try FileManager.default.removeItem(atPath: worktree)

        do {
            try await fixture.worktree.repository.removeWorktree(at: FilePath(worktree), force: true)
            XCTFail("a single --force must not remove a locked worktree")
        } catch is GitError {}
        try await fixture.worktree.repository.removeWorktree(at: FilePath(worktree), force: true, overridingLock: true)

        let linked = try await fixture.worktree.repository.worktrees().filter { !$0.isMain }
        XCTAssertEqual(linked, [])
    }
}

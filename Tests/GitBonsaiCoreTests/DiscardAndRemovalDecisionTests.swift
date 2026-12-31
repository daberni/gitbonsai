import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// Discarding all changes, deleting a branch with its worktree and removing a worktree ask first; each answer leads to its own outcome, and no answer changes nothing.
@MainActor
final class DiscardAndRemovalDecisionTests: XCTestCase {
    private var fixture: RepositoryFixture!
    private var loaded: LoadedRepository!

    override func setUp() async throws {
        fixture = try RepositoryFixture()
        loaded = try await LoadedRepository(fixture.repo)
    }

    override func tearDown() async throws {
        loaded.loader.close()
        fixture.remove()
    }

    private var repo: FixtureRepo { fixture.repo }

    private func branchExists(_ name: String) -> Bool {
        (try? repo.git("rev-parse", "--verify", "-q", "refs/heads/\(name)")) != nil
    }

    // MARK: Discarding all changes

    private func staging(_ spy: StagingSpy) async -> StagingUseCase {
        await loaded.loader.refresh()
        let staging = StagingUseCase(context: loaded.context, trash: Trash(move: repo.moveToTrash))
        staging.delegate = spy
        return staging
    }

    /// An edit to a tracked file and an untracked file.
    private func makeChanges() throws -> (tracked: URL, untracked: URL) {
        try repo.write("two.txt", "edited\n")
        try repo.write("new.txt", "new\n")
        return (repo.url.appendingPathComponent("two.txt"), repo.url.appendingPathComponent("new.txt"))
    }

    func testDiscardOnlyUntrackedFilesAsksAboutThemAlone() async throws {
        try repo.write("one-new.txt", "one")
        try repo.write("two-new.txt", "two")
        let spy = StagingSpy()
        spy.discardAllChoices = [nil, .includingUntracked]
        let staging = await staging(spy)
        staging.discardAll(.everything)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(spy.discardAllAsked.map { [$0.files, $0.untracked] }, [[0, 2]])
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo.url.appendingPathComponent("one-new.txt").path))
        staging.discardAll(.everything)
        try await waitUntil { spy.outcomes.count == 2 }
        XCTAssertEqual(spy.outcomes, [.declined, .succeeded])
        XCTAssertEqual(try repo.git("status", "--porcelain"), "")
    }

    func testDiscardAllKeepsUntrackedFilesWhenTheyAreLeftOut() async throws {
        let (_, untracked) = try makeChanges()
        let spy = StagingSpy()
        spy.discardAllChoices = [.tracked]
        let staging = await staging(spy)
        staging.discardAll(.unstaged)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(try repo.git("status", "--porcelain", "--", "two.txt"), "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: untracked.path))
        XCTAssertEqual(spy.discardAllAsked.map { [$0.files, $0.untracked] }, [[1, 1]])
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testDiscardAllMovesUntrackedFilesToTheTrashWhenIncluded() async throws {
        let (_, untracked) = try makeChanges()
        let spy = StagingSpy()
        spy.discardAllChoices = [.includingUntracked]
        let staging = await staging(spy)
        staging.discardAll(.unstaged)
        try await waitUntil { !FileManager.default.fileExists(atPath: untracked.path) }
        XCTAssertEqual(repo.trashed, ["new.txt"])
        XCTAssertEqual(try repo.git("status", "--porcelain", "--", "two.txt"), "")
    }

    func testDiscardAllChangesNothingWithoutAnAnswer() async throws {
        let (tracked, untracked) = try makeChanges()
        let spy = StagingSpy()
        let staging = await staging(spy)
        staging.discardAll(.unstaged)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(try String(contentsOf: tracked, encoding: .utf8), "edited\n")
        XCTAssertTrue(FileManager.default.fileExists(atPath: untracked.path))
    }

    // MARK: A branch checked out in another worktree

    private func otherWorktree() throws -> Worktree {
        try XCTUnwrap(loaded.state.snapshot.worktrees.first { !$0.worktree.isMain }?.worktree)
    }

    /// A branch checked out in another worktree only goes together with that worktree, after asking.
    func testDeletingABranchOfAnotherWorktreeAsksAndKeepsBothOnNo() async throws {
        let spy = DeleteBranchSpy()
        let delete = DeleteBranchUseCase(context: loaded.context)
        delete.delegate = spy
        delete.delete(try loaded.ref("other"), worktree: try otherWorktree())
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(spy.askedWithWorktree, [.localBranch("other")])
        XCTAssertTrue(branchExists("other"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.worktreePath))
    }

    func testDeletingABranchOfAnotherWorktreeRemovesBothOnYesAndCanBeUndone() async throws {
        let spy = DeleteBranchSpy()
        spy.deleteWithWorktree = true
        let delete = DeleteBranchUseCase(context: loaded.context)
        delete.delegate = spy
        delete.delete(try loaded.ref("other"), worktree: try otherWorktree())
        try await waitUntil { !self.branchExists("other") && self.loaded.context.undoOffer != nil }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.worktreePath))
        XCTAssertEqual(loaded.context.undoOffer?.operation, "git branch -d")
        XCTAssertTrue(spy.failures.isEmpty)
    }

    /// "Delete Branches…" of a branch checked out in another worktree removes the worktree with the local branch and the chosen remote branch.
    func testDeletingABranchOfAnotherWorktreeOffersItsRemoteBranch() async throws {
        try repo.git("push", "-q", "-u", "origin", "other")
        await loaded.loader.refresh()
        let spy = DeleteBranchSpy()
        spy.chooseTargets = { $0.targets }
        let delete = DeleteBranchUseCase(context: loaded.context)
        delete.delegate = spy
        delete.deleteEverywhere(try loaded.ref("other"), worktree: try otherWorktree())
        try await waitUntil { !self.branchExists("other") && (try? self.fixture.origin.git("rev-parse", "--verify", "-q", "refs/heads/other")) == nil }
        XCTAssertEqual(spy.askedTargetsWithWorktree, [.localBranch("other")])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.worktreePath))
        XCTAssertTrue(spy.failures.isEmpty)
    }

    // MARK: Removing a worktree

    /// Removing a worktree asks first; without an answer nothing is removed.
    func testRemovingAWorktreeAsksFirst() async throws {
        let spy = RemoveWorktreeSpy()
        let remove = RemoveWorktreeUseCase(context: loaded.context)
        remove.delegate = spy
        let other = try otherWorktree()
        remove.remove(other)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(spy.asked.map(\.path), [other.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.worktreePath))
    }

    func testRemovingAWorktreeWithItsBranchRemovesBoth() async throws {
        let spy = RemoveWorktreeSpy()
        spy.removal = .withBranch
        let remove = RemoveWorktreeUseCase(context: loaded.context)
        remove.delegate = spy
        remove.remove(try otherWorktree())
        try await waitUntil { !self.branchExists("other") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.worktreePath))
    }

    /// The one question names the commits only the branch holds, so confirming it deletes an unmerged branch without a second prompt.
    func testRemovingAWorktreeWithAnUnmergedBranchAsksOnce() async throws {
        let other = try otherWorktree()
        try repo.git("-C", fixture.worktreePath, "commit", "-q", "--allow-empty", "-m", "w1")
        try repo.git("-C", fixture.worktreePath, "commit", "-q", "--allow-empty", "-m", "w2")
        let spy = RemoveWorktreeSpy()
        spy.removal = .withBranch
        let remove = RemoveWorktreeUseCase(context: loaded.context)
        remove.delegate = spy
        remove.remove(other)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(spy.unmergedCommitsAsked, [2])
        XCTAssertEqual(spy.askedToDeleteUnmerged, [])
        XCTAssertFalse(branchExists("other"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.worktreePath))
    }
}

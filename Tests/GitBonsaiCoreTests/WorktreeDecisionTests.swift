import Foundation
import GitBonsaiTestSupport
import GitEngine
import System
import XCTest
@testable import GitBonsaiCore

/// Creating, locking and unlocking a worktree in a real repository: what each target checks out where, that the current worktree stays as it is, and how failures come back.
@MainActor
final class WorktreeDecisionTests: XCTestCase {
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

    /// A folder next to the repository, removed with the fixture.
    private var linkedPath: FilePath { FilePath(repo.url.deletingLastPathComponent().appendingPathComponent("linked").path) }

    private func inLinked(_ arguments: String...) throws -> String { try repo.git(["-C", linkedPath.string] + arguments) }

    // MARK: Create

    private func create(_ target: CreateWorktreeUseCase.Target) async throws {
        try await CreateWorktreeUseCase(context: loaded.context).run(at: linkedPath, target: target)
    }

    func testExistingBranchIsCheckedOutInTheNewWorktree() async throws {
        try await create(.existingBranch(.localBranch("feature")))

        XCTAssertEqual(try inLinked("branch", "--show-current"), "feature")
        XCTAssertEqual(try inLinked("rev-parse", "HEAD"), fixture.feature.rawValue)
        XCTAssertEqual(try repo.git("branch", "--show-current"), "main")
    }

    /// A new branch checked out in its own worktree starts at the given commit and leaves the current worktree on its branch.
    func testNewBranchStartsAtTheRevisionInItsOwnWorktree() async throws {
        try await create(.newBranch(name: "topic", start: fixture.tagged.revision))

        XCTAssertEqual(try inLinked("branch", "--show-current"), "topic")
        XCTAssertEqual(try repo.objectName("topic"), fixture.tagged)
        XCTAssertEqual(try inLinked("rev-parse", "HEAD"), fixture.tagged.rawValue)
        XCTAssertEqual(try repo.git("branch", "--show-current"), "main")
    }

    /// The tab switches to the created worktree, so the use case hands over the listed one with its branch.
    func testCreatedWorktreeIsHandedToTheDelegate() async throws {
        let delegate = CreatedWorktreeRecorder()
        let useCase = CreateWorktreeUseCase(context: loaded.context)
        useCase.delegate = delegate
        try await useCase.run(at: linkedPath, target: .existingBranch(.localBranch("feature")))

        XCTAssertEqual(delegate.created.map { RealPath.of($0.path) }, [RealPath.of(linkedPath)])
        XCTAssertEqual(delegate.created.first?.branch, .localBranch("feature"))
    }

    func testDetachedWorktreeChecksOutTheCommitWithoutABranch() async throws {
        let branches = try repo.git("for-each-ref", "refs/heads/")
        try await create(.detached(fixture.tagged.revision))

        XCTAssertEqual(try inLinked("rev-parse", "HEAD"), fixture.tagged.rawValue)
        XCTAssertEqual(try inLinked("branch", "--show-current"), "")
        XCTAssertEqual(try repo.git("for-each-ref", "refs/heads/"), branches, "no branch created")
        XCTAssertEqual(try repo.git("branch", "--show-current"), "main")
    }

    /// other is checked out in the fixture's second worktree, so git refuses a second one.
    func testBranchCheckedOutElsewhereThrowsAndAddsNoWorktree() async throws {
        do {
            try await create(.existingBranch(.localBranch("other")))
            XCTFail("a second worktree on other was added")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: linkedPath.appending(".git").string))
    }

    // MARK: Lock

    private func secondWorktree() async throws -> Worktree {
        let worktrees = try await loaded.context.repository.worktrees()
        return try XCTUnwrap(worktrees.first { !$0.isMain })
    }

    /// The `locked` lines of `git worktree list --porcelain`.
    private func lockLines() -> [String] {
        ((try? repo.git("worktree", "list", "--porcelain")) ?? "").split(separator: "\n").map(String.init).filter { $0.hasPrefix("locked") }
    }

    private func lockUseCase(_ spy: WorktreeLockSpy) -> WorktreeLockUseCase {
        let useCase = WorktreeLockUseCase(context: loaded.context)
        useCase.delegate = spy
        return useCase
    }

    func testLockLocksTheWorktreeWithTheAnsweredReason() async throws {
        let worktree = try await secondWorktree()
        let spy = WorktreeLockSpy()
        spy.lock = WorktreeLockUseCase.Lock(reason: "on a USB disk")
        lockUseCase(spy).lock(worktree)

        try await waitUntil { self.lockLines().contains("locked on a USB disk") }
        XCTAssertEqual(spy.asked, 1)
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testLockWithoutAnAnswerLeavesTheWorktreeUnlocked() async throws {
        let spy = WorktreeLockSpy()
        lockUseCase(spy).lock(try await secondWorktree())
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.asked, 1)
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(lockLines(), [])
    }

    func testUnlockUnlocksALockedWorktree() async throws {
        try repo.git("worktree", "lock", fixture.worktreePath)
        let path = try await secondWorktree().path
        let spy = WorktreeLockSpy()
        lockUseCase(spy).unlock(path)
        try await waitUntil { self.lockLines().isEmpty }
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testUnlockOfAnUnlockedWorktreeReportsTheFailureAsUnlocking() async throws {
        let spy = WorktreeLockSpy()
        lockUseCase(spy).unlock(try await secondWorktree().path)
        try await waitUntil { !spy.failures.isEmpty }
        XCTAssertEqual(spy.failures, [true])
    }
}

@MainActor
private final class WorktreeLockSpy: WorktreeLockDelegate {
    var lock: WorktreeLockUseCase.Lock?
    private(set) var asked = 0
    /// `unlocking` of every failure.
    private(set) var failures: [Bool] = []
    private(set) var outcomes: [UseCaseOutcome] = []

    func worktreeLock(for worktree: Worktree) async -> WorktreeLockUseCase.Lock? {
        asked += 1
        return lock
    }

    func worktreeLockDidFail(_ failure: ActionRunner.Failure, unlocking: Bool) { failures.append(unlocking) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
private final class CreatedWorktreeRecorder: CreateWorktreeDelegate {
    var created: [Worktree] = []
    func showWorktreeCreation(from start: CreationStart?) {}
    func worktreeCreated(_ worktree: Worktree) { created.append(worktree) }
}

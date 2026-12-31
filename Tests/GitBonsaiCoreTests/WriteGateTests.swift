import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// A repository's writes run one at a time: one started while another runs waits its turn, also when a use case starts it on its own.
@MainActor
final class WriteGateTests: XCTestCase {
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

    /// Holds the write queue until the returned continuation is resumed; the write is under way once this returns.
    private func holdQueue() async throws -> (release: AsyncStream<Void>.Continuation, done: Task<Void, Error>) {
        let (stream, release) = AsyncStream<Void>.makeStream()
        let context = loaded.context
        let done = Task { @MainActor in
            try await context.write(operation: "held") {
                for await _ in stream { break }
            }
        }
        try await waitUntil { context.writes.running != nil }
        return (release, done)
    }

    func testSecondWriteWaitsForTheFirst() async throws {
        let held = try await holdQueue()
        var order: [String] = []
        let context = loaded.context
        let second = Task { @MainActor in try await context.write(operation: "second") { order.append("second") } }
        try await waitUntil { context.writes.pending.count == 1 }
        XCTAssertEqual(order, [])
        order.append("first")
        held.release.yield()
        try await held.done.value
        try await second.value
        XCTAssertEqual(order, ["first", "second"])
        XCTAssertNil(context.writes.running)
    }

    func testQueuedAmendTargetsTheWorktreeSelectedAtInvocation() async throws {
        let context = loaded.context
        let amend = CommitUseCase(context: context)
        let main = context.worktree
        let other = try XCTUnwrap(context.state.snapshot.worktreesByBranch[.localBranch("other")])
        let held = try await holdQueue()
        defer { held.release.finish() }

        loaded.loader.switchWorktree(to: other)
        XCTAssertNotEqual(context.state.currentBranch, .localBranch("main"), "A newly selected worktree must not advertise the previous branch to actions.")
        let otherHead = try fixture.repo.objectName("other")
        let saving = Task { await amend.run(.amend, message: "Amended in other", signOff: false, amending: otherHead) }
        try await waitUntil { context.writes.pending.count == 1 }
        loaded.loader.switchWorktree(to: main)
        held.release.yield()
        try await held.done.value
        await saving.value

        XCTAssertEqual(try fixture.repo.objectName("main"), fixture.head)
        XCTAssertEqual(try fixture.repo.git("log", "-1", "--format=%s", "other"), "Amended in other")
    }

    func testSameOperationWaitingIsQueuedOnce() async throws {
        let held = try await holdQueue()
        var runs = 0
        let context = loaded.context
        let first = Task { @MainActor in try await context.write(operation: "git reset --keep") { runs += 1 } }
        try await waitUntil { context.writes.pending.count == 1 }
        do {
            try await context.write(operation: "git reset --keep") { runs += 1 }
            XCTFail("a duplicate of a waiting write was queued")
        } catch is CancellationError {}
        held.release.yield()
        try await held.done.value
        try await first.value
        XCTAssertEqual(runs, 1)
    }

    /// A checkout runs outside `ActionRunner`; it still waits its turn instead of racing the running write for git's index lock.
    func testCheckoutStartedWhileAnotherWriteRunsWaitsItsTurn() async throws {
        let held = try await holdQueue()
        let context = loaded.context
        let feature = try loaded.ref("feature")
        let useCase = loaded.checkout
        let checkout = Task { @MainActor in try await useCase.run(.localBranch(feature)) }
        try await waitUntil { context.writes.pending.count == 1 }
        XCTAssertEqual(try fixture.repo.git("symbolic-ref", "--short", "HEAD"), "main")
        held.release.yield()
        try await held.done.value
        _ = try await checkout.value
        XCTAssertEqual(try fixture.repo.git("symbolic-ref", "--short", "HEAD"), "feature")
    }

    /// Two checkouts are the same operation only when they go to the same place: the second one waiting is not taken for a repeat of the first.
    func testCheckoutsOfDifferentBranchesBothWaitTheirTurn() async throws {
        try fixture.repo.git("branch", "extra")
        let held = try await holdQueue()
        let context = loaded.context
        let useCase = loaded.checkout
        let first = Task { @MainActor in try await useCase.run(.localBranch(.localBranch("feature"))) }
        try await waitUntil { context.writes.pending.count == 1 }
        let second = Task { @MainActor in try await useCase.run(.localBranch(.localBranch("extra"))) }
        try await waitUntil { context.writes.pending.count == 2 }
        held.release.yield()
        try await held.done.value
        _ = try await first.value
        _ = try await second.value
        XCTAssertEqual(try fixture.repo.git("symbolic-ref", "--short", "HEAD"), "extra")
    }

    /// Staging one file and then another are two writes: the second one waiting is not taken for a repeat of the first.
    func testStagingDifferentFilesBothWaitTheirTurn() async throws {
        try "one".write(to: fixture.repo.url.appendingPathComponent("one.txt"), atomically: true, encoding: .utf8)
        try "two".write(to: fixture.repo.url.appendingPathComponent("two.txt"), atomically: true, encoding: .utf8)
        let held = try await holdQueue()
        let context = loaded.context
        let staging = StagingUseCase(context: context, trash: Trash(move: fixture.repo.moveToTrash))
        staging.stage(["one.txt"])
        try await waitUntil { context.writes.pending.count == 1 }
        staging.stage(["two.txt"])
        try await waitUntil { context.writes.pending.count == 2 }
        held.release.yield()
        try await held.done.value
        try await waitUntil { context.writes.running == nil && context.writes.pending.isEmpty }
        XCTAssertEqual(try fixture.repo.git("diff", "--cached", "--name-only"), "one.txt\ntwo.txt")
    }
}

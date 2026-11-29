import GitEngine
import XCTest
@testable import GitBonsai

/// The tab's writes run one at a time: one started while another runs waits its turn, also when a use case starts it on its own.
@MainActor
final class WriteGateTests: XCTestCase {
    private var fixture: MenuFixtureRepo!
    private var tab: TabFixture!

    override func setUp() async throws {
        fixture = try MenuFixtureRepo()
        tab = TabFixture(fixture.repo)
        try await tab.load()
    }

    override func tearDown() async throws {
        tab.context.lifecycle.close()
        fixture.remove()
    }

    /// Holds the tab's write queue until the returned continuation is resumed; the write is under way once this returns.
    private func holdQueue() async throws -> (release: AsyncStream<Void>.Continuation, done: Task<Void, Error>) {
        let (stream, release) = AsyncStream<Void>.makeStream()
        let model = tab.model
        let done = Task { @MainActor in
            try await model.write(operation: "held") {
                for await _ in stream { break }
            }
        }
        try await waitUntil { !model.writes.isIdle }
        return (release, done)
    }

    func testSecondWriteWaitsForTheFirst() async throws {
        let held = try await holdQueue()
        var order: [String] = []
        let model = tab.model
        let second = Task { @MainActor in try await model.write(operation: "second") { order.append("second") } }
        try await waitUntil { model.writes.pending.count == 1 }
        XCTAssertEqual(order, [])
        order.append("first")
        held.release.yield()
        try await held.done.value
        try await second.value
        XCTAssertEqual(order, ["first", "second"])
        XCTAssertTrue(model.writes.isIdle)
    }

    func testSameOperationWaitingIsQueuedOnce() async throws {
        let held = try await holdQueue()
        var runs = 0
        let model = tab.model
        let first = Task { @MainActor in try await model.write(operation: "git reset --keep") { runs += 1 } }
        try await waitUntil { model.writes.pending.count == 1 }
        do {
            try await model.write(operation: "git reset --keep") { runs += 1 }
            XCTFail("a duplicate of a waiting write was queued")
        } catch is CancellationError {}
        held.release.yield()
        try await held.done.value
        try await first.value
        XCTAssertEqual(runs, 1)
    }

    func testCancelledWaitingWriteDoesNotRun() async throws {
        let held = try await holdQueue()
        var ran = false
        let model = tab.model
        let waiting = Task { @MainActor in try await model.write(operation: "waiting") { ran = true } }
        try await waitUntil { model.writes.pending.count == 1 }
        model.writes.cancel(model.writes.pending[0])
        do {
            try await waiting.value
            XCTFail("a cancelled write ended normally")
        } catch is CancellationError {}
        held.release.yield()
        try await held.done.value
        XCTAssertFalse(ran)
    }

    /// A checkout runs outside `ActionRunner`; it still waits its turn instead of racing the running write for git's index lock.
    func testCheckoutStartedWhileAnotherWriteRunsWaitsItsTurn() async throws {
        let held = try await holdQueue()
        let model = tab.model
        let feature = try tab.ref("feature")
        let checkout = Task { @MainActor in await model.checkout(.localBranch(feature)) }
        try await waitUntil { model.writes.pending.count == 1 }
        XCTAssertEqual(try fixture.repo.git("symbolic-ref", "--short", "HEAD"), "main")
        held.release.yield()
        try await held.done.value
        guard case .done = await checkout.value else { return XCTFail("checkout did not run after the held write") }
        XCTAssertEqual(try fixture.repo.git("symbolic-ref", "--short", "HEAD"), "feature")
    }
}

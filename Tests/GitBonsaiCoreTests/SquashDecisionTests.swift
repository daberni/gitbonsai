import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

@MainActor
private final class SquashSpy: SquashDelegate {
    /// The answer to the message question; nil cancels.
    var message: String?
    private(set) var asked: [(count: Int, proposed: String)] = []
    private(set) var failures: [ActionRunner.Failure] = []
    private(set) var outcomes: [UseCaseOutcome] = []

    func squashMessage(for count: Int, proposed: String, hint: PublishedRewrite?) async -> String? {
        asked.append((count, proposed))
        return message
    }

    func squashDidFail(_ failure: ActionRunner.Failure) { failures.append(failure) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

/// Squashing selected commits on main (a, b, c, d): the message question, what the answer does to the history, cancel, and a selection that cannot be planned.
@MainActor
final class SquashDecisionTests: XCTestCase {
    private var repo: FixtureRepo!
    private var loaded: LoadedRepository!
    private var use: SquashUseCase!
    private var spy: SquashSpy!

    override func setUp() async throws {
        repo = try FixtureRepo(name: "squash")
        try repo.commit("a", file: "a.txt")
        try repo.commit("b", file: "b.txt")
        try repo.commit("c", file: "c.txt")
        try repo.commit("d", file: "d.txt")
        loaded = try await LoadedRepository(repo)
        spy = SquashSpy()
        use = SquashUseCase(context: loaded.context, interactiveRebase: InteractiveRebaseUseCase(context: loaded.context))
        use.delegate = spy
    }

    override func tearDown() async throws {
        loaded.loader.close()
        repo.remove()
    }

    private func subjects() throws -> [String] {
        try repo.git("log", "--format=%s").split(separator: "\n").map(String.init)
    }

    private func ids(_ subjects: String...) throws -> [ObjectName] {
        try subjects.map { try loaded.commit(subject: $0).id }
    }

    func testAnsweredMessageBecomesTheOneCommitAndCommitsAboveAreReplayed() async throws {
        spy.message = "  b and c\n\n"
        use.squash(try ids("c", "b"))
        try await waitUntil { (try? self.subjects()) == ["d", "b and c", "a"] }
        XCTAssertEqual(spy.asked.first?.count, 2)
        XCTAssertTrue(spy.asked.first?.proposed.contains("b") == true && spy.asked.first?.proposed.contains("c") == true, spy.asked.first?.proposed ?? "")
        XCTAssertEqual(try repo.git("log", "-1", "--format=%B", "HEAD~1"), "b and c", "the message is trimmed")
        XCTAssertEqual(try repo.git("ls-tree", "--name-only", "HEAD~1"), "a.txt\nb.txt\nc.txt")
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testCancelledMessageLeavesTheHistory() async throws {
        let head = try repo.objectName("HEAD")
        use.squash(try ids("b", "c"))
        try await waitUntil { self.spy.outcomes.count == 1 }
        XCTAssertEqual(spy.asked.count, 1)
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(try repo.objectName("HEAD"), head)
    }

    func testSelectionThatCannotBePlannedFailsWithoutAQuestion() async throws {
        let head = try repo.objectName("HEAD")
        use.squash(try ids("b", "d"))
        try await waitUntil { !self.spy.failures.isEmpty }
        guard case .failed(let error, nil) = spy.failures[0] else { return XCTFail("expected a plain failure, got \(spy.failures)") }
        XCTAssertEqual(error as? RebasePlanError, .notConsecutive)
        XCTAssertTrue(spy.asked.isEmpty)
        XCTAssertEqual(try repo.objectName("HEAD"), head)
    }

    /// Tracked local changes are stashed for the squash and come back.
    func testLocalChangesAreCarriedThrough() async throws {
        try repo.write("a.txt", "local\n")
        await loaded.loader.refresh()
        spy.message = "b and c"
        use.squash(try ids("b", "c"))
        try await waitUntil { (try? self.subjects()) == ["d", "b and c", "a"] }
        try await waitUntil { (try? self.repo.git("status", "--porcelain", "--untracked-files=no")).map { $0.hasSuffix("M a.txt") } == true }
        XCTAssertEqual(try repo.git("stash", "list"), "")
        XCTAssertEqual(try String(contentsOf: repo.url.appendingPathComponent("a.txt"), encoding: .utf8), "local\n")
    }
}

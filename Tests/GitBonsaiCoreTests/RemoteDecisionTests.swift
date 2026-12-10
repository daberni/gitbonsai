import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// Adding, editing and removing a remote in a real repository with a fixture remote: what is asked, what each answer does to the configuration and the remote branches, and that removal can be undone.
@MainActor
final class RemoteDecisionTests: XCTestCase {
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

    private func remoteURL(_ name: String) -> String? { try? repo.git("remote", "get-url", name) }

    private func remotes() throws -> [String] { try repo.git("remote").split(separator: "\n").map(String.init) }

    private func editRemote(_ spy: EditRemoteSpy) -> EditRemoteUseCase {
        let useCase = EditRemoteUseCase(context: loaded.context)
        useCase.delegate = spy
        return useCase
    }

    // MARK: Add

    func testAddAsksWithTheTakenNamesAndAddsAndFetchesTheRemote() async throws {
        let spy = EditRemoteSpy()
        spy.request = EditRemoteUseCase.Request(name: Remote("mirror"), url: fixture.origin.path, fetch: true)
        editRemote(spy).add()

        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(try repo.objectName("refs/remotes/mirror/feature"), fixture.feature)
        XCTAssertEqual(spy.questions.map(\.mode), [.add])
        XCTAssertEqual(spy.questions.first?.existing, [Remote("origin")])
        XCTAssertEqual(remoteURL("mirror"), fixture.origin.path)
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testAddWithoutFetchLeavesTheNewRemoteUnfetched() async throws {
        let spy = EditRemoteSpy()
        spy.request = EditRemoteUseCase.Request(name: Remote("mirror"), url: fixture.origin.path, fetch: false)
        editRemote(spy).add()

        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(remoteURL("mirror"), fixture.origin.path)
        XCTAssertEqual(try repo.git("for-each-ref", "refs/remotes/mirror/"), "")
    }

    func testAddWithoutAnAnswerAddsNothing() async throws {
        let spy = EditRemoteSpy()
        editRemote(spy).add()
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(spy.questions.count, 1)
        XCTAssertEqual(try remotes(), ["origin"])
    }

    func testAddingATakenNameReportsTheFailureAndFetchesNothing() async throws {
        let spy = EditRemoteSpy()
        spy.request = EditRemoteUseCase.Request(name: Remote("origin"), url: "/elsewhere", fetch: true)
        editRemote(spy).add()
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.failed])
        XCTAssertEqual(spy.failures, [.add])
        XCTAssertEqual(remoteURL("origin"), fixture.origin.path)
    }

    /// While the first question is open, a second request does not ask again.
    func testASecondRequestWhileAskingAsksNothing() async throws {
        let spy = EditRemoteSpy()
        spy.holdsAnswer = true
        let useCase = editRemote(spy)
        useCase.add()
        try await waitUntil { spy.questions.count == 1 }
        useCase.add()
        useCase.edit(Remote("origin"))
        try await waitUntil { spy.outcomes.count == 2 }
        XCTAssertEqual(spy.outcomes, [.declined, .declined])
        XCTAssertEqual(spy.questions.count, 1)
        spy.answer(nil)
        try await waitUntil { spy.outcomes.count == 3 }
    }

    // MARK: Edit

    func testEditAsksWithTheCurrentNameAndURLAndRenamesAndRepointsTheRemote() async throws {
        let spy = EditRemoteSpy()
        spy.request = EditRemoteUseCase.Request(name: Remote("upstream"), url: "/elsewhere", fetch: false)
        editRemote(spy).edit(Remote("origin"))

        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(remoteURL("upstream"), "/elsewhere")
        XCTAssertEqual(spy.questions.map(\.mode), [.edit(name: Remote("origin"), url: fixture.origin.path)])
        XCTAssertEqual(try remotes(), ["upstream"])
        XCTAssertEqual(try repo.objectName("refs/remotes/upstream/feature"), fixture.feature, "a rename keeps the remote branches")
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testEditOfOnlyTheURLKeepsTheName() async throws {
        let spy = EditRemoteSpy()
        spy.request = EditRemoteUseCase.Request(name: Remote("origin"), url: "/elsewhere", fetch: false)
        editRemote(spy).edit(Remote("origin"))
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(remoteURL("origin"), "/elsewhere")
        XCTAssertEqual(try remotes(), ["origin"])
    }

    func testEditWithoutAnAnswerChangesNothing() async throws {
        let spy = EditRemoteSpy()
        editRemote(spy).edit(Remote("origin"))
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(try remotes(), ["origin"])
        XCTAssertEqual(remoteURL("origin"), fixture.origin.path)
    }

    /// A failed rename stops before the URL changes.
    func testFailedRenameReportsTheFailureAndKeepsTheURL() async throws {
        try repo.git("remote", "add", "mirror", "/mirror")
        let spy = EditRemoteSpy()
        spy.request = EditRemoteUseCase.Request(name: Remote("mirror"), url: "/elsewhere", fetch: false)
        editRemote(spy).edit(Remote("origin"))
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.failed])
        XCTAssertEqual(spy.failures, [.edit])
        XCTAssertEqual(remoteURL("origin"), fixture.origin.path)
        XCTAssertEqual(remoteURL("mirror"), "/mirror")
    }

    // MARK: Remove

    func testRemoveRunsWithoutAskingAndItsUndoBringsTheRemoteBack() async throws {
        try repo.git("config", "remote.origin.pushurl", "/push")
        let spy = RemoveRemoteSpy()
        let useCase = RemoveRemoteUseCase(context: loaded.context)
        useCase.delegate = spy
        useCase.remove(Remote("origin"))

        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(try remotes(), [])
        let offer = try XCTUnwrap(loaded.context.undoOffer)
        XCTAssertEqual(offer.operation, "git remote remove origin")
        XCTAssertEqual(try repo.git("for-each-ref", "refs/remotes/origin/"), "")

        try await loaded.context.worktree.undo(offer.step)
        XCTAssertEqual(remoteURL("origin"), fixture.origin.path)
        XCTAssertEqual(try repo.git("config", "remote.origin.pushurl"), "/push", "undo restores the configuration as it was")
        XCTAssertEqual(spy.failures, 0)
    }

    func testRemovingAnUnknownRemoteReportsTheFailure() async throws {
        let spy = RemoveRemoteSpy()
        let useCase = RemoveRemoteUseCase(context: loaded.context)
        useCase.delegate = spy
        useCase.remove(Remote("missing"))
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.failed])
        XCTAssertEqual(spy.failures, 1)
        XCTAssertNil(loaded.context.undoOffer)
        XCTAssertEqual(try remotes(), ["origin"])
    }
}

@MainActor
private final class EditRemoteSpy: EditRemoteDelegate {
    var request: EditRemoteUseCase.Request?
    /// Keeps the question open until `answer` is called.
    var holdsAnswer = false
    private(set) var questions: [EditRemoteUseCase.Question] = []
    private(set) var failures: [EditRemoteUseCase.Operation] = []
    private(set) var outcomes: [UseCaseOutcome] = []
    private var pending: CheckedContinuation<EditRemoteUseCase.Request?, Never>?

    func remoteDetails(_ question: EditRemoteUseCase.Question) async -> EditRemoteUseCase.Request? {
        questions.append(question)
        guard holdsAnswer else { return request }
        return await withCheckedContinuation { pending = $0 }
    }

    func answer(_ request: EditRemoteUseCase.Request?) {
        pending?.resume(returning: request)
        pending = nil
    }

    func remoteEditDidFail(_ operation: EditRemoteUseCase.Operation, _ failure: ActionRunner.Failure) { failures.append(operation) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
private final class RemoveRemoteSpy: RemoveRemoteDelegate {
    private(set) var failures = 0
    private(set) var outcomes: [UseCaseOutcome] = []

    func remoteRemovalDidFail(_ failure: ActionRunner.Failure) { failures += 1 }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

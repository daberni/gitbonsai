import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// Creating, deleting, fetching and pushing a tag against a real repository and its remote: what is asked, what each answer does locally and on the remote, and that no answer changes nothing.
@MainActor
final class TagDecisionTests: XCTestCase {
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
    private var origin: FixtureRepo { fixture.origin }

    private func tags(in repo: FixtureRepo) throws -> [String] {
        try repo.git("tag", "--list").split(separator: "\n").map(String.init)
    }

    // MARK: Create

    private func createTag(at target: CreateTagUseCase.Target, annotated: Bool, answering answer: (name: String, message: String?)?) async throws -> CreateTagSpy {
        let spy = CreateTagSpy()
        spy.answer = answer
        let useCase = CreateTagUseCase(context: loaded.context)
        useCase.delegate = spy
        useCase.createTag(at: target, subject: "c2", annotated: annotated)
        try await waitUntil { spy.asked == 1 }
        return spy
    }

    func testCreatesALightweightTagAtTheCommit() async throws {
        let spy = try await createTag(at: .commit(fixture.tagged), annotated: false, answering: ("v2", nil))
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(try repo.objectName("refs/tags/v2"), fixture.tagged)
        XCTAssertEqual(try repo.git("cat-file", "-t", "v2"), "commit")
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testCreatesAnAnnotatedTagAtTheRefWithTheMessage() async throws {
        _ = try await createTag(at: .ref(.localBranch("feature")), annotated: true, answering: ("v2", "Release two"))
        try await waitUntil { (try? self.repo.git("cat-file", "-t", "v2")) == "tag" }
        XCTAssertEqual(try repo.objectName("v2^{commit}"), fixture.feature)
        XCTAssertEqual(try repo.git("tag", "-l", "--format=%(contents:subject)", "v2"), "Release two")
    }

    func testCreateTagWithoutAnAnswerCreatesNothing() async throws {
        let spy = try await createTag(at: .commit(fixture.root), annotated: false, answering: nil)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(try tags(in: repo), ["v1"])
    }

    func testCreatingAnExistingTagReportsTheFailureAndKeepsIt() async throws {
        let spy = try await createTag(at: .commit(fixture.root), annotated: false, answering: ("v1", nil))
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.failed])
        XCTAssertEqual(spy.failures.count, 1)
        XCTAssertEqual(try repo.objectName("v1"), fixture.tagged)
    }

    // MARK: Delete

    private func deleteTag(_ name: String, candidates: [(remote: Remote, isChecked: Bool)], answering remotes: [Remote]?) -> DeleteTagSpy {
        let spy = DeleteTagSpy()
        spy.remotes = remotes
        let useCase = DeleteTagUseCase(context: loaded.context)
        useCase.delegate = spy
        useCase.delete(.tag(name), remoteCandidates: candidates)
        return spy
    }

    /// A tag whose commits a branch reaches and no remote has goes at once, undoable.
    func testDeletingAMergedLocalTagRunsWithoutAskingAndOffersUndo() async throws {
        let spy = deleteTag("v1", candidates: [], answering: nil)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(try tags(in: repo), [])
        XCTAssertTrue(spy.asked.isEmpty)
        XCTAssertEqual(loaded.context.undoOffer?.operation, "git tag --delete v1")
    }

    func testDeletingATagOnlyItReachesAsksAsUnmerged() async throws {
        let lone = ObjectName(try repo.git("commit-tree", "main^{tree}", "-p", "main", "-m", "lone"))
        try repo.git("tag", "lone", lone)
        await loaded.loader.refresh()

        let spy = deleteTag("lone", candidates: [], answering: nil)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(spy.asked.map(\.isUnmerged), [true])
        XCTAssertEqual(try repo.objectName("lone"), lone, "no answer keeps it")
    }

    func testDeletingATagTheRemoteHasDeletesItOnTheChosenRemoteToo() async throws {
        try repo.git("push", "-q", "origin", "v1")
        let spy = deleteTag("v1", candidates: [(Remote("origin"), true)], answering: [Remote("origin")])
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(try tags(in: origin), [])
        XCTAssertEqual(try tags(in: repo), [])
        XCTAssertEqual(spy.asked.map(\.isUnmerged), [false])
        XCTAssertEqual(spy.asked.first?.candidates, ["origin"])
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testDeletingATagWithoutChoosingTheRemoteKeepsItThere() async throws {
        try repo.git("push", "-q", "origin", "v1")
        let spy = deleteTag("v1", candidates: [(Remote("origin"), true)], answering: [])
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(try tags(in: repo), [])
        XCTAssertEqual(try tags(in: origin), ["v1"])
        XCTAssertEqual(spy.asked.count, 1)
    }

    func testDeletingATagWithoutAnAnswerKeepsItEverywhere() async throws {
        try repo.git("push", "-q", "origin", "v1")
        let spy = deleteTag("v1", candidates: [(Remote("origin"), true)], answering: nil)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(try tags(in: repo), ["v1"])
        XCTAssertEqual(try tags(in: origin), ["v1"])
    }

    /// The local tag goes even when the remote refuses; the failure names that remote.
    func testFailedRemoteDeletionIsReportedForThatRemote() async throws {
        try repo.git("remote", "add", "gone", repo.url.appendingPathComponent("missing.git").path)
        let spy = deleteTag("v1", candidates: [(Remote("gone"), false)], answering: [Remote("gone")])
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.failed])
        XCTAssertEqual(spy.failures, [Remote("gone")])
        XCTAssertEqual(try tags(in: repo), [])
    }

    func testRemoteOnlyTagIsDeletedThereOnlyWhenConfirmed() async throws {
        try origin.git("tag", "remote-only", fixture.root)
        for confirm in [false, true] {
            let spy = DeleteTagSpy()
            spy.confirmRemote = confirm
            let useCase = DeleteTagUseCase(context: loaded.context)
            useCase.delegate = spy
            useCase.deleteRemotely(.tag("remote-only"), on: Remote("origin"))
            try await waitUntil { spy.outcomes.count == 1 }
            XCTAssertEqual(spy.confirmations, 1)
            XCTAssertEqual(spy.outcomes, [confirm ? .succeeded : .declined])
            XCTAssertEqual(try tags(in: origin), confirm ? [] : ["remote-only"])
        }
    }

    // MARK: Sync

    private func syncTag() -> (useCase: SyncTagUseCase, spy: SyncTagSpy) {
        let spy = SyncTagSpy()
        let useCase = SyncTagUseCase(context: loaded.context)
        useCase.delegate = spy
        return (useCase, spy)
    }

    func testFetchBringsInATagOnlyTheRemoteHas() async throws {
        try origin.git("tag", "remote-only", fixture.root)
        let (useCase, spy) = syncTag()
        useCase.fetch(.tag("remote-only"), from: Remote("origin"))
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(try repo.objectName("refs/tags/remote-only"), fixture.root)
        XCTAssertTrue(spy.fetchFailures.isEmpty)
    }

    func testFetchOfATagTheRemoteLacksReportsTheFailure() async throws {
        let (useCase, spy) = syncTag()
        useCase.fetch(.tag("missing"), from: Remote("origin"))
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.failed])
        XCTAssertEqual(spy.fetchFailures.count, 1)
    }

    func testPushOfANewTagRunsWithoutAsking() async throws {
        let (useCase, spy) = syncTag()
        useCase.push(.tag("v1"), to: Remote("origin"))
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(try origin.objectName("refs/tags/v1"), fixture.tagged)
        XCTAssertTrue(spy.replaceAsked.isEmpty)
    }

    /// The remote has v1 at another commit: the push asks whether to replace it, and only a yes overwrites it.
    func testPushOfATagTheRemoteHasElsewhereReplacesItOnlyWhenConfirmed() async throws {
        try origin.git("tag", "v1", fixture.root)
        for replace in [false, true] {
            let (useCase, spy) = syncTag()
            spy.replace = replace
            useCase.push(.tag("v1"), to: Remote("origin"))
            try await waitUntil { spy.outcomes.count == 1 }
            XCTAssertEqual(spy.replaceAsked.count, 1)
            XCTAssertEqual(spy.outcomes, [replace ? .succeeded : .declined])
            XCTAssertEqual(try origin.objectName("refs/tags/v1"), replace ? fixture.tagged : fixture.root)
            XCTAssertTrue(spy.pushFailures.isEmpty, "a declined replacement is no failure")
        }
    }
}

@MainActor
private final class CreateTagSpy: CreateTagDelegate {
    var answer: (name: String, message: String?)?
    private(set) var asked = 0
    private(set) var failures: [ActionRunner.Failure] = []
    private(set) var outcomes: [UseCaseOutcome] = []

    func createTagDetails(at target: CreateTagUseCase.Target, subject: String?, annotated: Bool) async -> (name: String, message: String?)? {
        asked += 1
        return answer
    }

    func createTagDidFail(_ failure: ActionRunner.Failure) { failures.append(failure) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
private final class DeleteTagSpy: DeleteTagDelegate {
    var remotes: [Remote]?
    var confirmRemote = false
    private(set) var asked: [(candidates: [Remote], isUnmerged: Bool)] = []
    private(set) var confirmations = 0
    /// The remote of every failure, nil for the local deletion.
    private(set) var failures: [Remote?] = []
    private(set) var outcomes: [UseCaseOutcome] = []

    func tagRemotesToDelete(_ tag: Ref, on candidates: [(remote: Remote, isChecked: Bool)], isUnmerged: Bool) async -> [Remote]? {
        asked.append((candidates.map(\.remote), isUnmerged))
        return remotes
    }

    func tagShouldDelete(_ tag: Ref, on remote: Remote) async -> Bool {
        confirmations += 1
        return confirmRemote
    }

    func tagDeleteDidFail(_ failure: ActionRunner.Failure, on remote: Remote?) { failures.append(remote) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
private final class SyncTagSpy: SyncTagDelegate {
    var replace = false
    private(set) var replaceAsked: [Ref] = []
    private(set) var fetchFailures: [ActionRunner.Failure] = []
    private(set) var pushFailures: [ActionRunner.Failure] = []
    private(set) var outcomes: [UseCaseOutcome] = []

    func tagShouldReplace(_ tag: Ref, on remote: Remote) async -> Bool {
        replaceAsked.append(tag)
        return replace
    }

    func tagFetchDidFail(_ failure: ActionRunner.Failure) { fetchFailures.append(failure) }
    func tagPushDidFail(_ failure: ActionRunner.Failure) { pushFailures.append(failure) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

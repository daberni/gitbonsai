import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// Creating a branch, renaming it and setting its upstream in a real repository: where a new branch starts, what each answer does to the refs, and that no answer changes nothing.
@MainActor
final class BranchDecisionTests: XCTestCase {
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

    private func currentBranch() throws -> String { try repo.git("branch", "--show-current") }

    // MARK: Create

    private var create: CreateBranchUseCase { CreateBranchUseCase(context: loaded.context, checkout: loaded.checkout) }

    func testCreatingABranchWithCheckoutSwitchesToIt() async throws {
        try await create.run(name: "topic", start: Ref.localBranch("main").revision, checkout: true)

        XCTAssertEqual(try currentBranch(), "topic")
        XCTAssertEqual(try repo.objectName("topic"), fixture.head)
    }

    func testCreatingABranchWithoutCheckoutStaysOnTheCurrentBranch() async throws {
        try await create.run(name: "topic", start: fixture.root.revision, checkout: false)

        XCTAssertEqual(try repo.objectName("topic"), fixture.root)
        XCTAssertEqual(try currentBranch(), "main")
    }

    /// origin/topic and a local topic at another commit: the new branch starts at the remote ref, not at the local branch of the same short name.
    func testBranchFromARemoteRefStartsAtThatExactRefDespiteAMatchingLocalName() async throws {
        let remote = Ref.remoteBranch("topic", on: "origin")
        try repo.git("update-ref", remote.rawValue, fixture.tagged)
        try repo.git("branch", "topic", "HEAD")
        await loaded.loader.refresh()

        try await create.run(name: "copy", start: remote.revision, checkout: false)

        XCTAssertEqual(try repo.objectName("copy"), fixture.tagged)
        XCTAssertEqual(try currentBranch(), "main")
    }

    func testCreatingABranchThatExistsThrowsAndLeavesIt() async throws {
        do {
            try await create.run(name: "feature", start: fixture.root.revision, checkout: false)
            XCTFail("creating an existing branch succeeded")
        } catch {}
        XCTAssertEqual(try repo.objectName("feature"), fixture.feature)
    }

    // MARK: Rename

    private func rename(_ branch: String, answering name: String?) async throws -> RenameSpy {
        let spy = RenameSpy()
        spy.name = name
        let rename = RenameBranchUseCase(context: loaded.context)
        rename.delegate = spy
        rename.rename(try loaded.ref(branch))
        try await waitUntil { !spy.asked.isEmpty }
        return spy
    }

    func testRenameMovesTheBranchToTheAnsweredName() async throws {
        let spy = try await rename("feature", answering: "renamed")
        try await waitUntil { (try? self.repo.objectName("renamed")) == self.fixture.feature }
        XCTAssertEqual(spy.asked, [.localBranch("feature")])
        XCTAssertThrowsError(try repo.objectName("refs/heads/feature"))
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testRenameWithoutAnAnswerOrToTheSameNameKeepsTheBranch() async throws {
        for answer in [nil, "feature"] {
            let spy = try await rename("feature", answering: answer)
            try await waitUntil { spy.outcomes.count == 1 }
            XCTAssertEqual(spy.outcomes, [.declined])
            XCTAssertEqual(try repo.git("for-each-ref", "--format=%(refname:short)", "refs/heads/"), "feature\nmain\nother")
            XCTAssertTrue(spy.failures.isEmpty)
        }
    }

    func testRenameToATakenNameReportsTheFailure() async throws {
        let spy = try await rename("feature", answering: "main")
        try await waitUntil { !spy.failures.isEmpty }
        XCTAssertEqual(try repo.objectName("feature"), fixture.feature)
        XCTAssertEqual(try repo.objectName("main"), fixture.head)
    }

    // MARK: Upstream

    private func setUpstream(of branch: String, answering choice: SetBranchUpstreamUseCase.Choice?) async throws -> UpstreamSpy {
        let spy = UpstreamSpy()
        spy.choice = choice
        let useCase = SetBranchUpstreamUseCase(context: loaded.context)
        useCase.delegate = spy
        useCase.setUpstream(of: try loaded.ref(branch))
        try await waitUntil { !spy.questions.isEmpty }
        return spy
    }

    private func upstream(of branch: String) -> String? {
        try? repo.git("rev-parse", "--abbrev-ref", "\(branch)@{upstream}")
    }

    func testUpstreamQuestionSuggestsTheCurrentUpstreamAndOffersRemoval() async throws {
        let spy = try await setUpstream(of: "feature", answering: nil)
        let question = try XCTUnwrap(spy.questions.first)
        XCTAssertEqual(question.suggested?.ref, .remoteBranch("feature", on: "origin"))
        XCTAssertTrue(question.canRemove)
    }

    func testUpstreamQuestionOffersNoRemovalForABranchWithoutUpstream() async throws {
        let spy = try await setUpstream(of: "other", answering: nil)
        XCTAssertEqual(spy.questions.first?.canRemove, false)
    }

    func testUpstreamSetsTheChosenRemoteBranch() async throws {
        let spy = try await setUpstream(of: "feature", answering: .set(.remoteBranch("main", on: "origin")))
        try await waitUntil { self.upstream(of: "feature") == "origin/main" }
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testUpstreamRemovesTheUpstreamOnRemove() async throws {
        _ = try await setUpstream(of: "feature", answering: .remove)
        try await waitUntil { self.upstream(of: "feature") == nil }
    }

    func testUpstreamWithoutAnAnswerKeepsIt() async throws {
        let spy = try await setUpstream(of: "feature", answering: nil)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(upstream(of: "feature"), "origin/feature")
    }

    func testUpstreamToAMissingRemoteBranchReportsTheFailure() async throws {
        let spy = try await setUpstream(of: "feature", answering: .set(.remoteBranch("missing", on: "origin")))
        try await waitUntil { !spy.failures.isEmpty }
        XCTAssertEqual(upstream(of: "feature"), "origin/feature")
    }
}

@MainActor
private final class RenameSpy: RenameBranchDelegate {
    var name: String?
    private(set) var asked: [Ref] = []
    private(set) var failures: [ActionRunner.Failure] = []
    private(set) var outcomes: [UseCaseOutcome] = []

    func renameBranchNewName(for branch: Ref) async -> String? {
        asked.append(branch)
        return name
    }

    func renameBranchDidFail(_ failure: ActionRunner.Failure) { failures.append(failure) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
private final class UpstreamSpy: SetBranchUpstreamDelegate {
    var choice: SetBranchUpstreamUseCase.Choice?
    private(set) var questions: [SetBranchUpstreamUseCase.Question] = []
    private(set) var failures: [ActionRunner.Failure] = []
    private(set) var outcomes: [UseCaseOutcome] = []

    func branchUpstreamChoice(for question: SetBranchUpstreamUseCase.Question) async -> SetBranchUpstreamUseCase.Choice? {
        questions.append(question)
        return choice
    }

    func branchUpstreamDidFail(_ failure: ActionRunner.Failure) { failures.append(failure) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

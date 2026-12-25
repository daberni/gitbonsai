import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// Pull, push and the update to a remote branch when both sides have commits of their own: each answer leads to its own git outcome in a real repository, and no answer changes nothing.
@MainActor
final class RemoteBranchDecisionTests: XCTestCase {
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

    private func reload() async throws {
        loaded.loader.close()
        loaded = try await LoadedRepository(repo)
    }

    // MARK: Pull of a branch that has diverged

    /// feature, checked out nowhere, has a commit of its own and origin's feature one the local branch lacks; the pull fetches it.
    private func divergeFeature() async throws -> (local: ObjectName, remote: ObjectName) {
        let origin = fixture.origin
        let remote = ObjectName(try origin.git("commit-tree", "feature^{tree}", "-p", "feature", "-m", "remote f2"))
        try origin.git("update-ref", "refs/heads/feature", remote)
        try repo.git("switch", "-q", "feature")
        let local = try repo.commit("local f2", file: "local.txt")
        try repo.git("switch", "-q", "main")
        try await reload()
        return (local, remote)
    }

    private func pullFeature(answering wayOut: PullUseCase.DivergedWayOut?, whileAsked: @escaping () -> Void = {}) async throws -> PullSpy {
        let spy = PullSpy()
        spy.wayOut = wayOut
        spy.whileAsked = whileAsked
        let pull = PullUseCase(context: loaded.context, checkout: loaded.checkout)
        pull.delegate = spy
        await pull.pullBranch(try loaded.ref("feature"))
        return spy
    }

    func testPullOfADivergedBranchResetsItToItsUpstreamOnReset() async throws {
        let (_, remote) = try await divergeFeature()
        let spy = try await pullFeature(answering: .reset)
        XCTAssertEqual(try repo.objectName("feature"), remote)
        XCTAssertEqual(spy.diverged.map { [$0.ahead, $0.behind] }, [[1, 1]])
        XCTAssertEqual(spy.diverged.first?.upstream, .remoteBranch("feature", on: "origin"))
        XCTAssertEqual(spy.resets, [.localBranch("feature")])
        XCTAssertEqual(loaded.context.undoOffer?.operation, "git update-ref refs/heads/feature")
        XCTAssertTrue(spy.failures.isEmpty)
    }

    /// The question named one commit to drop; another one made while it was open is not dropped with it.
    func testResetOfADivergedBranchRefusesWhenItMovedDuringTheQuestion() async throws {
        let (local, _) = try await divergeFeature()
        let later = ObjectName(try repo.git("commit-tree", "\(local)^{tree}", "-p", local.rawValue, "-m", "made meanwhile"))
        let repo = repo
        let spy = try await pullFeature(answering: .reset) { try! repo.git("update-ref", "refs/heads/feature", later) }
        XCTAssertEqual(try repo.objectName("feature"), later)
        XCTAssertEqual(spy.resets, [])
        XCTAssertEqual(spy.failures.compactMap { ($0 as? GitError)?.kind }, [.refMoved(.localBranch("feature"))])
        XCTAssertEqual(spy.outcomes, [.failed])
    }

    func testPullOfADivergedBranchKeepsItWithoutAnAnswer() async throws {
        let (local, _) = try await divergeFeature()
        let spy = try await pullFeature(answering: nil)
        XCTAssertEqual(spy.diverged.count, 1)
        XCTAssertEqual(try repo.objectName("feature"), local)
        XCTAssertEqual(try repo.git("rev-parse", "--abbrev-ref", "HEAD"), "main")
    }

    func testPullOfADivergedBranchChecksItOutOnCheckoutAndPull() async throws {
        _ = try await divergeFeature()
        let spy = try await pullFeature(answering: .checkoutAndPull)
        XCTAssertEqual(spy.diverged.count, 1)
        XCTAssertEqual(try repo.git("rev-parse", "--abbrev-ref", "HEAD"), "feature")
    }

    // MARK: Push that the remote rejects

    private func pushUseCase(_ spy: PushSpy) -> PushUseCase {
        let fetch = FetchUseCase(context: loaded.context)
        let push = PushUseCase(context: loaded.context, fetchUseCase: fetch, pull: PullUseCase(context: loaded.context, checkout: loaded.checkout))
        push.delegate = spy
        return push
    }

    /// feature and origin's feature each have a commit the other lacks, and the remote one is fetched, so the lease of a forced push holds.
    private func pushDivergedFeature(_ push: PushUseCase) async throws -> (local: ObjectName, remote: ObjectName) {
        let commits = try await divergeFeature()
        try repo.git("fetch", "-q", "origin")
        await loaded.loader.refresh()
        push.push(.branch(try loaded.ref("feature"), remote: Remote("origin"), remoteBranch: "refs/heads/feature", setUpstream: false, forceWithLease: false), upstream: try loaded.ref("origin/feature"))
        return commits
    }

    func testRejectedPushOverwritesTheRemoteBranchOnForce() async throws {
        let spy = PushSpy()
        spy.choice = .forceWithLease
        let push = pushUseCase(spy)
        let (local, _) = try await pushDivergedFeature(push)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(try fixture.origin.objectName("feature"), local)
        XCTAssertEqual(spy.rejections, [false], "pulling first is on offer only for the checked-out branch")
        XCTAssertEqual(spy.failures, [])
    }

    func testRejectedPushLeavesTheRemoteBranchWhenDismissed() async throws {
        let spy = PushSpy()
        let push = pushUseCase(spy)
        let (_, remote) = try await pushDivergedFeature(push)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(try fixture.origin.objectName("feature"), remote)
        XCTAssertEqual(spy.failures, [])
    }

    func testStaleForcePushFetchesRemoteTipWithoutOverwritingIt() async throws {
        let (local, remote) = try await divergeFeature()
        let branch = try loaded.ref("feature")
        let upstream = try XCTUnwrap(loaded.state.snapshot.refs.branch(branch)?.upstream)
        XCTAssertNotEqual(try repo.objectName("origin/feature"), remote)
        let spy = PushSpy()
        spy.choice = .forceWithLease
        let push = pushUseCase(spy)

        push.push(branch, to: upstream)

        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.failed])
        XCTAssertEqual(spy.refusedForce, [.remoteBranch("feature", on: "origin")])
        XCTAssertEqual(try repo.objectName("origin/feature"), remote)
        XCTAssertNotNil(loaded.state.history.rowIndex(of: remote))
        XCTAssertEqual(try fixture.origin.objectName("feature"), remote)
        XCTAssertEqual(try repo.objectName("feature"), local)
    }

    func testRejectedPushOfTheCheckedOutBranchOffersToPullFirst() async throws {
        _ = try await divergeFeature()
        try repo.git("switch", "-q", "feature")
        await loaded.loader.refresh()
        let spy = PushSpy()
        let push = pushUseCase(spy)
        push.pushCurrent()
        try await waitUntil { !spy.rejections.isEmpty }
        XCTAssertEqual(spy.rejections, [true])
    }

    func testRejectedPushDuringMergeOmitsPullAndPushAgain() async throws {
        _ = try await divergeFeature()
        try repo.git("switch", "-q", "feature")
        try repo.git("merge", "--no-commit", "--no-ff", "main")
        await loaded.loader.refresh()
        XCTAssertEqual(loaded.state.commandState.operation, .merge)
        let spy = PushSpy()
        let push = pushUseCase(spy)
        push.pushCurrent()
        try await waitUntil { !spy.rejections.isEmpty }
        XCTAssertEqual(spy.rejections, [false])
    }

    /// Pull and Push again pulls in the configured mode and pushes the joined branch.
    func testRejectedPushPullsAndPushesAgain() async throws {
        let (local, remote) = try await divergeFeature()
        try repo.git("switch", "-q", "feature")
        try repo.git("config", "pull.rebase", "false")
        await loaded.loader.refresh()
        let spy = PushSpy()
        spy.choice = .pullAndPushAgain
        let push = pushUseCase(spy)
        push.pushCurrent()
        try await waitUntil { (try? self.fixture.origin.objectName("feature")) == (try? self.repo.objectName("feature")) }
        let parents = try repo.git("rev-list", "--parents", "-n", "1", "feature").split(separator: " ").dropFirst().map { ObjectName(String($0)) }
        XCTAssertEqual(Set(parents), [local, remote], "the pull merged both before the second push")
        XCTAssertEqual(spy.rejections, [true])
        XCTAssertEqual(spy.failures, [])
    }

    // MARK: Bringing a checked-out branch up to its remote branch

    /// main has a commit of its own and origin/main one main lacks.
    private func divergeMain() async throws -> (local: ObjectName, remote: ObjectName) {
        let remote = ObjectName(try repo.git("commit-tree", "main^{tree}", "-p", "main", "-m", "remote c4"))
        let local = try repo.commit("local c4", file: "local.txt")
        try repo.git("update-ref", "refs/remotes/origin/main", remote)
        try await reload()
        return (local, remote)
    }

    private func updateMain(choosing choice: UpstreamUpdateUseCase.OwnCommitsChoice) async throws -> UpstreamUpdateSpy {
        let spy = UpstreamUpdateSpy()
        spy.choice = choice
        let update = UpstreamUpdateUseCase(context: loaded.context, delegate: spy)
        await update.update(try loaded.ref("main"), to: try loaded.ref("origin/main"), worktreePath: nil)
        return spy
    }

    func testUpstreamUpdateDropsOwnCommitsOnReset() async throws {
        let (_, remote) = try await divergeMain()
        let spy = try await updateMain(choosing: .reset)
        XCTAssertEqual(try repo.objectName("main"), remote)
        XCTAssertEqual(spy.asked, [1])
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testUpstreamUpdateKeepsOwnCommitsOnKeep() async throws {
        let (local, _) = try await divergeMain()
        let spy = try await updateMain(choosing: .keep)
        XCTAssertEqual(try repo.objectName("main"), local)
        XCTAssertEqual(spy.asked.count, 1)
    }

    func testUpstreamUpdateJoinsOnJoin() async throws {
        let (local, remote) = try await divergeMain()
        try repo.git("config", "pull.rebase", "false")
        await loaded.loader.refresh()
        _ = try await updateMain(choosing: .join)
        let parents = try repo.git("rev-list", "--parents", "-n", "1", "main").split(separator: " ").dropFirst().map { ObjectName(String($0)) }
        XCTAssertEqual(Set(parents), [local, remote], "a merge of both")
    }
}

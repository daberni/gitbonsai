import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

@MainActor
private final class RebaseOntoSpy: RebaseOntoDelegate {
    private(set) var failures: [ActionRunner.Failure] = []
    private(set) var ownCommits: [(branch: Ref, count: Int, without: RebaseBase.Reason)] = []
    private(set) var left: [ChangesLeftInStash] = []
    private(set) var outcomes: [UseCaseOutcome] = []

    func rebaseOntoDidFail(_ failure: ActionRunner.Failure) { failures.append(failure) }
    func rebaseOntoDidRebaseOwnCommits(of branch: Ref, count: Int, without reason: RebaseBase.Reason) { ownCommits.append((branch, count, reason)) }
    func historyOperationDidSkip(_ report: OperationReport) {}
    func changesLeftInStash(_ left: ChangesLeftInStash) { self.left.append(left) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

/// The one-click rebase of the current branch: which form a commit offers, only the branch's own commits on a clear base, and a plain rebase otherwise.
@MainActor
final class RebaseOntoDecisionTests: XCTestCase {
    private var repo: FixtureRepo!
    private var loaded: LoadedRepository!
    private var use: RebaseOntoUseCase!
    private var spy: RebaseOntoSpy!

    override func tearDown() async throws {
        loaded?.loader.close()
        repo?.remove()
    }

    private func load() async throws {
        loaded = try await LoadedRepository(repo)
        spy = RebaseOntoSpy()
        use = RebaseOntoUseCase(context: loaded.context, interactive: InteractiveRebaseUseCase(context: loaded.context))
        use.delegate = spy
    }

    private func subjects(_ range: String) throws -> [String] {
        try repo.git("log", "--format=%s", range).split(separator: "\n").map(String.init)
    }

    /// main: base - m1 - p1' - p2' (the parent's commits picked); parent: base - p1 - p2; stacked: p2 - s1 - s2, checked out.
    private func stacked() async throws {
        repo = try FixtureRepo(name: "rebase-onto")
        try repo.commit("base")
        try repo.git("switch", "-q", "-c", "parent")
        try repo.commit("p1", file: "p1.txt")
        try repo.commit("p2", file: "p2.txt")
        try repo.git("switch", "-q", "-c", "stacked")
        try repo.commit("s1", file: "s1.txt")
        try repo.commit("s2", file: "s2.txt")
        try repo.git("switch", "-q", "main")
        try repo.commit("m1", file: "m1.txt")
        try repo.git("cherry-pick", "main..parent")
        try repo.git("switch", "-q", "stacked")
        try await load()
    }

    // MARK: Offer

    func testOfferDependsOnWhereTheCommitIsFromHead() async throws {
        repo = try FixtureRepo(name: "rebase-offer")
        try repo.commit("base")
        try repo.git("switch", "-q", "-c", "other")
        try repo.commit("other", file: "other.txt")
        try repo.git("switch", "-q", "main")
        try repo.commit("head", file: "head.txt")
        try repo.git("switch", "-q", "-c", "ahead")
        try repo.commit("ahead", file: "ahead.txt")
        try repo.git("switch", "-q", "main")
        try await load()

        XCTAssertNil(use.offer(for: try loaded.commit(subject: "ahead")), "a descendant of HEAD only fast-forwards")
        guard case .inPlace? = use.offer(for: try loaded.commit(subject: "base")) else { return XCTFail("a commit of the branch rewrites in place") }
        guard case .onto? = use.offer(for: try loaded.commit(subject: "other")) else { return XCTFail("a commit off the branch is a target") }
    }

    // MARK: Running

    /// Covers RebaseOntoMenuTests.testClearBaseMovesOnlyTheBranchsOwnCommitsAndSaysWhatStayed and testSidebarRebaseMovesOnlyTheBranchsOwnCommitsToo.
    func testClearBaseMovesOnlyTheBranchsOwnCommitsAndSaysWhatStayed() async throws {
        try await stacked()
        use.rebase(.localBranch("stacked"), onto: try loaded.ref("main"))
        try await waitUntil { !self.spy.ownCommits.isEmpty }
        XCTAssertEqual(try subjects("main..stacked"), ["s2", "s1"])
        XCTAssertEqual(spy.ownCommits.first?.count, 2)
        XCTAssertEqual(spy.ownCommits.first?.without, .branch(.localBranch("parent")))
        XCTAssertTrue(spy.failures.isEmpty)
    }

    /// Covers RebaseOntoMenuTests.testAmbiguousBaseRunsAPlainRebase.
    func testAmbiguousBaseRunsAPlainRebaseOfEveryCommit() async throws {
        repo = try FixtureRepo(name: "rebase-ambiguous")
        try repo.commit("base")
        try repo.git("switch", "-q", "-c", "x")
        try repo.commit("x1", file: "x.txt")
        try repo.git("switch", "-q", "-c", "y", "main")
        try repo.commit("y1", file: "y.txt")
        try repo.git("switch", "-q", "-c", "work", "x")
        try repo.git("merge", "-q", "--no-edit", "y")
        try repo.commit("w1", file: "w1.txt")
        try repo.git("switch", "-q", "main")
        try repo.commit("m1", file: "m1.txt")
        try repo.git("switch", "-q", "work")
        try await load()

        use.rebase(.localBranch("work"), onto: try loaded.ref("main"))
        try await waitUntil { (try? self.subjects("main..work").sorted()) == ["w1", "x1", "y1"] }
        XCTAssertTrue(spy.ownCommits.isEmpty, "nothing was left out")
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testPlainRebaseStopsOnConflicts() async throws {
        repo = try FixtureRepo(name: "rebase-conflict")
        try repo.commit("base", file: "a.txt", contents: "base\n")
        try repo.git("switch", "-q", "-c", "work")
        let work = try repo.commit("work", file: "a.txt", contents: "work\n")
        try repo.git("switch", "-q", "main")
        let main = try repo.commit("main", file: "a.txt", contents: "main\n")
        try repo.git("switch", "-q", "work")
        try await load()

        await use.rebase(.localBranch("work"), onto: main, targetRef: try loaded.ref("main"), detection: .plain(moving: 1))
        try await waitUntil { !self.spy.failures.isEmpty }
        guard case .stoppedOnConflicts(.rebase, let files) = spy.failures[0] else { return XCTFail("expected a stop, got \(spy.failures)") }
        XCTAssertEqual(files, ["a.txt"])
        XCTAssertEqual(try repo.objectName("work"), work, "the branch moves only once the rebase finishes")
        try await waitUntil { self.spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.failed])
    }

    /// The plain rebase carries local changes with `--autostash`; when they conflict on the new base they stay in git's autostash and the delegate hears it.
    func testPlainRebaseReportsLocalChangesLeftInTheAutostash() async throws {
        repo = try FixtureRepo(name: "rebase-autostash")
        try repo.commit("base", file: "a.txt", contents: "base\n")
        try repo.git("switch", "-q", "-c", "work")
        try repo.commit("work", file: "w.txt")
        try repo.git("switch", "-q", "main")
        let main = try repo.commit("main", file: "a.txt", contents: "main\n")
        try repo.git("switch", "-q", "work")
        try repo.write("a.txt", "local\n")
        try await load()

        await use.rebase(.localBranch("work"), onto: main, targetRef: try loaded.ref("main"), detection: .plain(moving: 1))
        try await waitUntil { self.spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.failed], "changes left in the autostash end the rebase as failed")
        XCTAssertEqual(spy.left.first?.stash, "autostash")
        XCTAssertEqual(spy.left.first?.conflictedPaths, ["a.txt"])
        XCTAssertEqual(try subjects("main..work"), ["work"])
        XCTAssertTrue(spy.failures.isEmpty)
    }
}

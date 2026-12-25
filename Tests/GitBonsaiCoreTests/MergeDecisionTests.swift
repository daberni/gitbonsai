import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

@MainActor
private final class MergeSpy: MergeDelegate {
    private(set) var failures: [ActionRunner.Failure] = []
    private(set) var outcomes: [UseCaseOutcome] = []
    func mergeDidFail(_ failure: ActionRunner.Failure) { failures.append(failure) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

/// Merging a branch into the checked-out one: a merge commit, a stop on conflicts, and a refusal for local changes that offers a retry with them stashed.
@MainActor
final class MergeDecisionTests: XCTestCase {
    private var repo: FixtureRepo!
    private var loaded: LoadedRepository!
    private var use: MergeUseCase!

    override func tearDown() async throws {
        loaded?.loader.close()
        repo?.remove()
    }

    /// `side` changes `sideFile` from base, main changes b.txt; HEAD is on main.
    private func load(sideFile: String) async throws {
        repo = try FixtureRepo(name: "merge")
        try repo.commit("base", file: "b.txt", contents: "base\n")
        try repo.git("switch", "-q", "-c", "side")
        try repo.commit("side", file: sideFile, contents: "side\n")
        try repo.git("switch", "-q", "main")
        try repo.commit("main", file: "b.txt", contents: "main\n")
        loaded = try await LoadedRepository(repo)
    }

    private func mergeSide() throws -> MergeSpy {
        let spy = MergeSpy()
        use = MergeUseCase(context: loaded.context)
        use.delegate = spy
        use.merge(try loaded.ref("side"))
        return spy
    }

    func testMergeCommitJoinsTheBranchNamedInItsMessage() async throws {
        try await load(sideFile: "side.txt")
        let main = try repo.objectName("main")
        let side = try repo.objectName("side")
        let spy = try mergeSide()
        try await waitUntil { (try? self.repo.objectName("HEAD")) != main }
        XCTAssertEqual(try repo.git("log", "-1", "--format=%P"), "\(main.rawValue) \(side.rawValue)")
        XCTAssertEqual(try repo.git("log", "-1", "--format=%s"), "Merge branch 'side'")
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testConflictsStopTheMergeAndAreReported() async throws {
        try await load(sideFile: "b.txt")
        let main = try repo.objectName("main")
        let spy = try mergeSide()
        try await waitUntil { !spy.failures.isEmpty }
        guard case .stoppedOnConflicts(.merge, let files) = spy.failures[0] else { return XCTFail("expected a stop, got \(spy.failures)") }
        XCTAssertEqual(files, ["b.txt"])
        XCTAssertEqual(try repo.objectName("HEAD"), main, "nothing is committed while the merge stands")
        XCTAssertEqual(loaded.state.operationProgress?.kind, .merge)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.failed])
    }

    /// Local changes to a file the merge brings in: git refuses, HEAD stays, and the retry merges with the changes set aside and brought back.
    func testRefusalForLocalChangesOffersAStashedRetry() async throws {
        try await load(sideFile: "side.txt")
        try repo.write("side.txt", "local\n")
        try repo.git("add", "side.txt")
        await loaded.loader.refresh()
        let main = try repo.objectName("main")
        let spy = try mergeSide()
        try await waitUntil { !spy.failures.isEmpty }
        guard case .failed(_, let retry?) = spy.failures[0] else { return XCTFail("expected a refusal with a retry, got \(spy.failures)") }
        XCTAssertEqual(try repo.objectName("HEAD"), main)

        var left: [ChangesLeftInStash] = []
        var focuses: [HistoryFocusBehavior] = []
        loaded.loader.onChange = { if case .rowsRebuilt(_, let focus) = $0 { focuses.append(focus) } }
        retry { left.append($0) }
        try await waitUntil { !left.isEmpty && !focuses.isEmpty }
        XCTAssertEqual(focuses, [.current], "the history follows HEAD to the merge, as without the stash")
        XCTAssertEqual(try repo.git("log", "-1", "--format=%s"), "Merge branch 'side'")
        XCTAssertEqual(left.first?.conflictedPaths, ["side.txt"], "the local version of the merged file comes back conflicting")
    }
}

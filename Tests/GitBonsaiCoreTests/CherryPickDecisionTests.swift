import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

@MainActor
private final class CherryPickSpy: CherryPickDelegate {
    private(set) var failures: [ActionRunner.Failure] = []
    private(set) var outcomes: [UseCaseOutcome] = []
    func cherryPickDidFail(_ failure: ActionRunner.Failure) { failures.append(failure) }
    func historyOperationDidSkip(_ report: OperationReport) {}
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

/// Cherry-picking a commit of another branch onto HEAD.
@MainActor
final class CherryPickDecisionTests: XCTestCase {
    private var repo: FixtureRepo!
    private var loaded: LoadedRepository!
    private var use: CherryPickUseCase!

    override func tearDown() async throws {
        loaded?.loader.close()
        repo?.remove()
    }

    /// `side` changes `sideFile` from base, main changes b.txt; HEAD is on main.
    private func load(sideFile: String) async throws {
        repo = try FixtureRepo(name: "cherry-pick")
        try repo.commit("base", file: "b.txt", contents: "base\n")
        try repo.git("switch", "-q", "-c", "side")
        try repo.commit("side", file: sideFile, contents: "side\n")
        try repo.git("switch", "-q", "main")
        try repo.commit("main", file: "b.txt", contents: "main\n")
        loaded = try await LoadedRepository(repo)
    }

    private func cherryPickSide() throws -> CherryPickSpy {
        let spy = CherryPickSpy()
        use = CherryPickUseCase(context: loaded.context)
        use.delegate = spy
        use.cherryPick(try loaded.commit(subject: "side"))
        return spy
    }

    func testCherryPickCopiesTheCommitOntoHead() async throws {
        try await load(sideFile: "side.txt")
        let main = try repo.objectName("main")
        let spy = try cherryPickSide()
        try await waitUntil { (try? self.repo.objectName("HEAD")) != main }
        XCTAssertEqual(try repo.git("log", "-1", "--format=%s %P"), "side \(main.rawValue)")
        XCTAssertEqual(try repo.git("status", "--porcelain"), "")
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testConflictsStopTheCherryPick() async throws {
        try await load(sideFile: "b.txt")
        let main = try repo.objectName("main")
        let spy = try cherryPickSide()
        try await waitUntil { !spy.failures.isEmpty }
        guard case .stoppedOnConflicts(.cherryPick, let files) = spy.failures[0] else { return XCTFail("expected a stop, got \(spy.failures)") }
        XCTAssertEqual(files, ["b.txt"])
        XCTAssertEqual(try repo.objectName("HEAD"), main)
        XCTAssertEqual(loaded.state.operationProgress?.kind, .cherryPick)
    }
}

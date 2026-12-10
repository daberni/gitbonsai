import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

@MainActor
private final class RevertSpy: RevertCommitDelegate {
    private(set) var failures: [ActionRunner.Failure] = []
    private(set) var outcomes: [UseCaseOutcome] = []
    func revertDidFail(_ failure: ActionRunner.Failure) { failures.append(failure) }
    func historyOperationDidSkip(_ report: OperationReport) {}
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

/// Reverting a commit: a new commit undoing it, a merge reverted against its first parent, and a stop on conflicts.
@MainActor
final class RevertCommitDecisionTests: XCTestCase {
    private var repo: FixtureRepo!
    private var loaded: LoadedRepository!
    private var use: RevertCommitUseCase!

    override func tearDown() async throws {
        loaded?.loader.close()
        repo?.remove()
    }

    /// The commands the status line names for the last action.
    private var notedCommands: [String] {
        loaded.notes.compactMap { note in
            switch note {
            case .command(let line), .completed(let line, _): line
            default: nil
            }
        }
    }

    private func revert(subject: String) throws -> RevertSpy {
        let spy = RevertSpy()
        use = RevertCommitUseCase(context: loaded.context)
        use.delegate = spy
        use.revert(try loaded.commit(subject: subject))
        return spy
    }

    func testRevertAddsACommitThatUndoesTheChange() async throws {
        repo = try FixtureRepo(name: "revert")
        try repo.commit("base", file: "a.txt", contents: "base\n")
        try repo.commit("change", file: "a.txt", contents: "changed\n")
        let head = try repo.commit("later", file: "b.txt")
        loaded = try await LoadedRepository(repo)
        let spy = try revert(subject: "change")
        try await waitUntil { (try? self.repo.objectName("HEAD")) != head }
        XCTAssertEqual(try repo.git("log", "-1", "--format=%s"), "Revert \"change\"")
        XCTAssertEqual(try repo.git("show", "HEAD:a.txt"), "base")
        XCTAssertTrue(spy.failures.isEmpty)
    }

    /// A merge is reverted against its first parent: what the merged branch brought goes, and the status line names `-m 1`.
    func testMergeIsRevertedAgainstItsFirstParent() async throws {
        repo = try FixtureRepo(name: "revert-merge")
        try repo.commit("base")
        try repo.git("switch", "-q", "-c", "side")
        try repo.commit("side", file: "side.txt")
        try repo.git("switch", "-q", "main")
        try repo.commit("main", file: "main.txt")
        try repo.git("merge", "-q", "--no-edit", "side")
        let merge = try repo.objectName("HEAD")
        loaded = try await LoadedRepository(repo)
        let spy = try revert(subject: "Merge branch 'side'")
        try await waitUntil { (try? self.repo.objectName("HEAD")) != merge }
        try await waitUntil { self.notedCommands.contains("git revert -m 1") }
        XCTAssertEqual(try repo.git("ls-tree", "--name-only", "HEAD"), "file.txt\nmain.txt")
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testConflictsStopTheRevert() async throws {
        repo = try FixtureRepo(name: "revert-conflict")
        try repo.commit("base", file: "a.txt", contents: "base\n")
        try repo.commit("change", file: "a.txt", contents: "changed\n")
        let head = try repo.commit("again", file: "a.txt", contents: "again\n")
        loaded = try await LoadedRepository(repo)
        let spy = try revert(subject: "change")
        try await waitUntil { !spy.failures.isEmpty }
        guard case .stoppedOnConflicts(.revert, let files) = spy.failures[0] else { return XCTFail("expected a stop, got \(spy.failures)") }
        XCTAssertEqual(files, ["a.txt"])
        XCTAssertEqual(try repo.objectName("HEAD"), head)
    }
}

import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// How an action that stops on conflicts, or whose carried local changes conflict on the way back, reports it: the operation, the conflicted files and the stash that keeps the changes.
@MainActor
final class StopAndCarryOutcomeTests: XCTestCase {
    private var repo: FixtureRepo!
    private var loaded: LoadedRepository!

    override func tearDown() async throws {
        loaded?.loader.close()
        repo?.remove()
    }

    // MARK: Stops on conflicts

    /// `main` and `side` both change a.txt and b.txt from a common base; HEAD is on `main`.
    private func divergeBothFiles() async throws -> ObjectName {
        repo = try FixtureRepo(name: "conflict-stop")
        try repo.write("a.txt", "base\n")
        let base = try repo.commit("base", file: "b.txt", contents: "base\n")
        try repo.git("switch", "-q", "-c", "side")
        try repo.write("a.txt", "side\n")
        try repo.commit("side", file: "b.txt", contents: "side\n")
        try repo.git("switch", "-q", "main")
        try repo.write("a.txt", "main\n")
        try repo.commit("main", file: "b.txt", contents: "main\n")
        loaded = try await LoadedRepository(repo)
        return base
    }

    private func assertStopped(_ recorder: FailureRecorder, kind: OperationProgress.Kind, file: StaticString = #filePath, line: UInt = #line) {
        guard recorder.failures.count == 1, case .stoppedOnConflicts(let operation, let files) = recorder.failures[0] else {
            return XCTFail("expected one stop on conflicts, got \(recorder.failures)", file: file, line: line)
        }
        XCTAssertEqual(operation, kind, file: file, line: line)
        XCTAssertEqual(files, ["a.txt", "b.txt"], file: file, line: line)
        XCTAssertEqual(loaded.state.operationProgress?.kind, kind, "the refresh after the stop reads the operation", file: file, line: line)
    }

    func testMergeStopsWithTheOperationAndItsConflicts() async throws {
        _ = try await divergeBothFiles()
        let recorder = FailureRecorder()
        await loaded.context.runner.perform(failed: recorder.handler, note: "git merge") { try await $0.merge("side") }
        assertStopped(recorder, kind: .merge)
    }

    func testRebaseStopsWithTheOperationAndItsConflicts() async throws {
        let base = try await divergeBothFiles()
        let recorder = FailureRecorder()
        await loaded.context.runner.perform(failed: recorder.handler, note: "git rebase") { _ = try await $0.rebase(onto: "side", upstream: base, branch: .localBranch("main")) }
        assertStopped(recorder, kind: .rebase)
    }

    func testCherryPickStopsWithTheOperationAndItsConflicts() async throws {
        _ = try await divergeBothFiles()
        let side = try loaded.commit(try repo.objectName("side"))
        let recorder = FailureRecorder()
        await loaded.context.runner.perform(failed: recorder.handler, note: "git cherry-pick") { try await $0.cherryPick(side) }
        assertStopped(recorder, kind: .cherryPick)
    }

    func testRevertStopsWithTheOperationAndItsConflicts() async throws {
        // Reverting the base against main's changes conflicts in both files.
        let base = try await divergeBothFiles()
        let first = try loaded.commit(base)
        let recorder = FailureRecorder()
        await loaded.context.runner.perform(failed: recorder.handler, note: "git revert") { try await $0.revert(first) }
        assertStopped(recorder, kind: .revert)
    }

    // MARK: Fast-forward with local changes

    /// main at base; `dev` one commit ahead, changing shared.txt.
    private func devAhead() async throws -> ObjectName {
        repo = try FixtureRepo(name: "carry")
        try repo.commit("base", file: "shared.txt", contents: "base\n")
        try repo.git("switch", "-q", "-c", "dev")
        let dev = try repo.commit("dev", file: "shared.txt", contents: "dev\n")
        try repo.git("switch", "-q", "main")
        loaded = try await LoadedRepository(repo)
        return dev
    }

    func testFastForwardCarriesChangesWithoutAQuestion() async throws {
        let dev = try await devAhead()
        try repo.write("notes.txt", "local\n")
        await loaded.loader.refresh()
        let spy = FastForwardSpy()
        let fastForward = FastForwardUseCase(context: loaded.context)
        fastForward.delegate = spy
        fastForward.fastForward(to: .ref(.localBranch("dev"), at: dev))
        try await waitUntil { spy.outcomes.count > 0 }
        XCTAssertEqual(spy.succeeded, 1)
        XCTAssertEqual(try repo.objectName("HEAD"), dev)
        XCTAssertEqual(try String(contentsOf: repo.url.appendingPathComponent("notes.txt"), encoding: .utf8), "local\n")
    }

    func testCarriedChangesThatConflictStayInTheAutostash() async throws {
        let dev = try await devAhead()
        try repo.write("shared.txt", "local\n")
        await loaded.loader.refresh()
        let spy = FastForwardSpy()
        let fastForward = FastForwardUseCase(context: loaded.context)
        fastForward.delegate = spy
        fastForward.fastForward(to: .ref(.localBranch("dev"), at: dev))
        try await waitUntil { spy.outcomes.count > 0 }
        XCTAssertEqual(spy.left.map(\.stash), ["autostash"])
        XCTAssertEqual(spy.left.first?.conflictedPaths, ["shared.txt"])
        XCTAssertTrue(spy.failures.isEmpty)
        XCTAssertEqual(try repo.objectName("HEAD"), dev)
    }

    /// An untracked file in the way gets git's refusal with a retry that stashes it; the retry checks the target again, and finding HEAD moved meanwhile it restores the file and moves nothing.
    func testStashedFastForwardChecksTargetAgainAndReportsDivergence() async throws {
        _ = try await devAhead()
        try repo.git("switch", "dev")
        try repo.commit("add incoming", file: "incoming.txt", contents: "remote")
        try repo.git("switch", "main")
        try repo.write("incoming.txt", "local")
        let target = try repo.objectName("dev")
        await loaded.loader.refresh()
        let spy = FastForwardSpy()
        let fastForward = FastForwardUseCase(context: loaded.context)
        fastForward.delegate = spy
        fastForward.fastForward(to: .ref(.localBranch("dev"), at: target))
        try await waitUntil { spy.outcomes.count > 0 }
        guard case .failed(_, let retry?)? = spy.failures.first else { return XCTFail("expected a refusal with a stashed retry, got \(spy.failures)") }

        try repo.git("commit", "--allow-empty", "-qm", "local commit")
        let head = try repo.objectName("HEAD")
        retry { _ in XCTFail("the fast-forward tells its own delegate") }
        try await waitUntil { spy.outcomes.count > 1 }
        XCTAssertEqual(spy.outcomes.count, 2)
        XCTAssertTrue(spy.notMoved == [.diverged] || spy.failures.count == 2, "the retry ends in a refusal: \(spy.notMoved) \(spy.failures)")
        XCTAssertTrue(try repo.git("stash", "list").isEmpty)
        XCTAssertEqual(try repo.objectName("HEAD"), head)
        XCTAssertEqual(try String(contentsOf: repo.url.appendingPathComponent("incoming.txt"), encoding: .utf8), "local")
    }

    /// A command refused for local changes, retried with them stashed, that goes through while the changes conflict on their way back: they stay in the runner's named stash.
    func testStashedRetryThatConflictsLeavesTheChangesInItsStash() async throws {
        let dev = try await devAhead()
        try repo.write("shared.txt", "local\n")
        await loaded.loader.refresh()
        let recorder = FailureRecorder()
        var left: [ChangesLeftInStash] = []

        loaded.context.runner.retryStashed(failed: recorder.handler, note: "git merge --ff-only", status: nil, undo: .head, then: nil) { _ = try await $0.integrate(dev.revision, mode: .fastForwardOnly) }({ left.append($0) })
        try await waitUntil { !left.isEmpty }

        XCTAssertEqual(left.map(\.stash), ["GitBonsai: before git merge --ff-only"])
        XCTAssertEqual(left.first?.conflictedPaths, ["shared.txt"])
        XCTAssertTrue(recorder.failures.isEmpty)
        XCTAssertEqual(try repo.objectName("HEAD"), dev)
    }
}

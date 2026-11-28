import GitEngine
import XCTest
@testable import GitBonsai

/// Fast-forwarding with local changes: carried along without a question, and when they conflict on the way back, through the autostash or a stash after git's refusal, a toast with the count and the conflicted working directory.
@MainActor
final class CarryFeedbackTests: XCTestCase {
    private var repo: FixtureRepo!
    private var tab: TabFixture!
    private var dev: ObjectName = ""

    /// main at base; `dev` one commit ahead, changing shared.txt.
    override func setUp() async throws {
        repo = try FixtureRepo(name: "carry-feedback")
        try repo.commit("base", file: "shared.txt", contents: "base\n")
        try repo.git("switch", "-q", "-c", "dev")
        dev = try repo.commit("dev", file: "shared.txt", contents: "dev\n")
        try repo.git("switch", "-q", "main")
        tab = TabFixture(repo)
        try await tab.load()
    }

    override func tearDown() async throws {
        tab.context.lifecycle.close()
        try? FileManager.default.removeItem(at: repo.url)
    }

    func testFastForwardCarriesChangesWithoutAQuestion() async throws {
        try repo.write("notes.txt", "local\n")
        await tab.model.refresh(note: nil)
        let useCase = FastForwardUseCase(context: tab.context)

        useCase.fastForward(to: .commit(dev))
        try await waitUntil { tab.prompter.toasts.count == 1 }

        XCTAssertEqual(try repo.objectName("HEAD"), dev)
        XCTAssertEqual(tab.prompter.reports, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo.path + "/notes.txt"))
    }

    func testCarriedChangesThatConflictToastWithCountAndShowConflicts() async throws {
        try repo.write("shared.txt", "local\n")
        await tab.model.refresh(note: nil)
        let useCase = FastForwardUseCase(context: tab.context)

        useCase.fastForward(to: .commit(dev))
        try await waitUntil { tab.prompter.conflictsShown == 1 }

        XCTAssertEqual(tab.prompter.toasts, ["Local changes came back with conflicts in 1 file; the stash “autostash” stays"])
        XCTAssertEqual(tab.prompter.reports, [])
        XCTAssertEqual(try repo.objectName("HEAD"), dev)
    }

    func testStashedRetryThatConflictsToastsWithCountAndShowsConflicts() async throws {
        try repo.write("shared.txt", "local\n")
        await tab.model.refresh(note: nil)
        let runner = ActionRunner(context: tab.model, prompter: tab.prompter)
        let dev = dev

        runner.stashAndRetry(failure: "not fast-forwarded", conflict: nil, note: "git merge --ff-only", undo: .head, then: nil) { _ = try await $0.integrate(dev.revision, mode: .fastForwardOnly) }.run()
        try await waitUntil { tab.prompter.conflictsShown == 1 }

        XCTAssertEqual(tab.prompter.toasts, ["Local changes came back with conflicts in 1 file; the stash “GitBonsai: before git merge --ff-only” stays"])
        XCTAssertEqual(tab.prompter.reports, [])
        XCTAssertEqual(try repo.objectName("HEAD"), dev)
    }
}

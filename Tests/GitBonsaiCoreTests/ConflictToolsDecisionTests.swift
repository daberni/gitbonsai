import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// The external merge tool on a conflicted file of a stopped merge: its result is read back with its command named, and a second start for the same file while it runs is refused.
@MainActor
final class ConflictToolsDecisionTests: XCTestCase {
    private var repo: FixtureRepo!
    private var loaded: LoadedRepository!

    override func setUp() async throws {
        repo = try FixtureRepo(name: "conflict-tools")
        try repo.commit("base", file: "a.txt", contents: "base\n")
        try repo.git("switch", "-q", "-c", "side")
        try repo.commit("side", file: "a.txt", contents: "side\n")
        try repo.git("switch", "-q", "main")
        try repo.commit("main", file: "a.txt", contents: "main\n")
        XCTAssertThrowsError(try repo.git("merge", "side"))
        try repo.git("config", "merge.guitool", "scripted")
        try repo.git("config", "mergetool.scripted.trustExitCode", "true")
        loaded = try await LoadedRepository(repo)
    }

    override func tearDown() async throws {
        loaded.loader.close()
        repo.remove()
    }

    /// Covers ConflictFeedbackTests.testMergeToolCommandStagesTheResolutionAndReportsItsCommand.
    func testToolResultIsStagedAndTheCommandNamed() async throws {
        try repo.git("config", "mergetool.scripted.cmd", #"printf 'resolved\n' > "$MERGED""#)
        let tools = ConflictToolsUseCase(context: loaded.context)
        try await tools.merge("a.txt")
        XCTAssertEqual(try repo.git("show", ":a.txt"), "resolved")
        XCTAssertEqual(loaded.state.status?.conflicted.map(\.path), [])
        XCTAssertTrue(loaded.notes.contains { if case .command("git mergetool --gui") = $0 { true } else { false } })
        XCTAssertFalse(tools.isMerging("a.txt"))
    }

    func testSecondStartForTheSameFileWhileTheToolRunsIsRefused() async throws {
        try repo.git("config", "mergetool.scripted.cmd", #"sleep 1; printf 'resolved\n' > "$MERGED""#)
        let tools = ConflictToolsUseCase(context: loaded.context)
        let first = Task { try await tools.merge("a.txt") }
        try await waitUntil { tools.isMerging("a.txt") }
        do {
            try await tools.merge("a.txt")
            XCTFail("expected the second start to be refused")
        } catch is CancellationError {}
        try await first.value
        XCTAssertFalse(tools.isMerging("a.txt"))
        XCTAssertEqual(try repo.git("show", ":a.txt"), "resolved")
    }
}

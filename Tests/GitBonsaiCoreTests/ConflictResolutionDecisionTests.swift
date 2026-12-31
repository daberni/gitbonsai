import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// Resolving the conflicts of a stopped merge of `side` into `main`, which both changed a.txt and b.txt: what each resolution writes to the index and the working tree, the command it names, and a failed write.
@MainActor
final class ConflictResolutionDecisionTests: XCTestCase {
    private var repo: FixtureRepo!
    private var loaded: LoadedRepository!
    private var use: ConflictResolutionUseCase { ConflictResolutionUseCase(context: loaded.context) }

    override func setUp() async throws {
        repo = try FixtureRepo(name: "conflict-resolution")
        try repo.write("a.txt", "base\n")
        try repo.commit("base", file: "b.txt", contents: "base\n")
        try repo.git("switch", "-q", "-c", "side")
        try repo.write("a.txt", "side\n")
        try repo.commit("side", file: "b.txt", contents: "side\n")
        try repo.git("switch", "-q", "main")
        try repo.write("a.txt", "main\n")
        try repo.commit("main", file: "b.txt", contents: "main\n")
        XCTAssertThrowsError(try repo.git("merge", "side"))
        loaded = try await LoadedRepository(repo)
    }

    override func tearDown() async throws {
        loaded.loader.close()
        repo.remove()
    }

    private var conflicted: [String] { loaded.state.status?.conflicted.map(\.path) ?? [] }

    private func contents(_ path: String) throws -> String {
        try String(contentsOf: repo.url.appendingPathComponent(path), encoding: .utf8)
    }

    private var notedCommand: String? {
        loaded.notes.lazy.compactMap { if case .command(let line) = $0 { line } else { nil } }.first
    }

    func testTakingASideStagesThatVersionOfOnlyTheNamedFiles() async throws {
        try await use.resolve(.take(.theirs, ["a.txt"]))
        XCTAssertEqual(try repo.git("show", ":a.txt"), "side")
        XCTAssertEqual(try contents("a.txt"), "side\n")
        XCTAssertEqual(conflicted, ["b.txt"])
        XCTAssertEqual(notedCommand, "git checkout --theirs")

        try await use.resolve(.take(.ours, ["b.txt"]))
        XCTAssertEqual(try repo.git("show", ":b.txt"), "main")
        XCTAssertEqual(conflicted, [])
    }

    func testMarkResolvedStagesTheFileAsItIsAndKeepTakesOurs() async throws {
        try repo.write("a.txt", "edited\n")
        try await use.resolve(.markResolved(["a.txt"]))
        XCTAssertEqual(try repo.git("show", ":a.txt"), "edited")
        try await use.resolve(.keep(["b.txt"]))
        XCTAssertEqual(try repo.git("show", ":b.txt"), "main", "keep takes the version of the side that still has the file, ours first")
        XCTAssertEqual(conflicted, [])
        XCTAssertEqual(notedCommand, "git add")
    }

    func testDeleteRemovesTheFileFromIndexAndWorkingTree() async throws {
        try await use.resolve(.delete(["a.txt"]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo.url.appendingPathComponent("a.txt").path))
        XCTAssertEqual(try repo.git("ls-files", "a.txt"), "")
        XCTAssertEqual(conflicted, ["b.txt"])
        XCTAssertEqual(notedCommand, "git rm")
    }

    func testRestoringMarkersOpensAResolvedConflictAgain() async throws {
        try await use.resolve(.take(.ours, ["a.txt"]))
        XCTAssertEqual(conflicted, ["b.txt"])
        try await use.resolve(.restoreMarkers(["a.txt"]))
        XCTAssertEqual(conflicted, ["a.txt", "b.txt"])
        XCTAssertTrue(try contents("a.txt").contains("<<<<<<<"))
        XCTAssertEqual(notedCommand, "git checkout -m")
    }

    func testMergedTextIsWrittenAndStaged() async throws {
        try await use.resolve(.result(path: "a.txt", text: "both\n", encoding: .utf8, replacing: nil))
        XCTAssertEqual(try contents("a.txt"), "both\n")
        XCTAssertEqual(try repo.git("show", ":a.txt"), "both")
        XCTAssertEqual(conflicted, ["b.txt"])
    }

    /// A write git refuses throws to the caller and leaves the conflicts as they were, read again.
    func testFailedWriteThrowsAndLeavesTheConflicts() async throws {
        do {
            try await use.resolve(.restoreMarkers(["missing.txt"]))
            XCTFail("expected the write to fail")
        } catch {}
        XCTAssertEqual(conflicted, ["a.txt", "b.txt"])
        XCTAssertNil(notedCommand)
    }
}

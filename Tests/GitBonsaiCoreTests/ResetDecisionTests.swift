import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// Which resets ask before they run, what they say they would lose, and that one that runs leaves an undo point.
@MainActor
final class ResetDecisionTests: XCTestCase {
    private var fixture: RepositoryFixture!
    private var loaded: LoadedRepository!
    private var spy: ResetSpy!
    private var reset: ResetUseCase!

    override func setUp() async throws {
        fixture = try RepositoryFixture()
        loaded = try await LoadedRepository(fixture.repo)
        spy = ResetSpy()
    }

    override func tearDown() async throws {
        loaded.loader.close()
        fixture.remove()
    }

    private var repo: FixtureRepo { fixture.repo }
    private func headSHA() throws -> ObjectName { try repo.objectName("HEAD") }

    /// Resets main to `target` with the reset reading the repository as it is now; waits until it asked or ran.
    private func runReset(to target: ObjectName, mode: ResetMode = .hard) async throws {
        loaded.loader.close()
        loaded = try await LoadedRepository(repo)
        reset = ResetUseCase(context: loaded.context)
        reset.delegate = spy
        let read = await loaded.state.repository.readCommit(target.revision)
        let commit = try XCTUnwrap(read)
        reset.reset(try loaded.ref("main"), to: commit, mode: mode)
        try await waitUntil { !self.spy.losses.isEmpty || self.loaded.context.undoOffer != nil }
    }

    private func localContents(_ relativePath: String) throws -> String {
        try String(contentsOf: repo.url.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// The hard reset asked about losing local changes, and with no answer nothing moved and nothing was overwritten.
    private func assertAskedAndPreserved(_ relativePath: String, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(spy.losses, [.localChanges], file: file, line: line)
        XCTAssertEqual(try headSHA(), fixture.head, file: file, line: line)
        XCTAssertEqual(try localContents(relativePath), "local", file: file, line: line)
        XCTAssertNil(loaded.context.undoOffer, file: file, line: line)
    }

    // MARK: Uncommitted changes

    /// Only a hard reset over uncommitted changes asks: those changes cannot come back.
    func testHardResetOverChangesAsksAndDoesNothingOnNo() async throws {
        try repo.write("three.txt", "uncommitted\n")
        try await runReset(to: fixture.root)
        try await waitUntil { self.spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(spy.losses, [.localChanges])
        XCTAssertEqual(try headSHA(), fixture.head)
        XCTAssertNil(loaded.context.undoOffer)
    }

    func testHardResetOverChangesRunsOnYesWithAnUndoPoint() async throws {
        try repo.write("three.txt", "uncommitted\n")
        spy.proceed = true
        try await runReset(to: fixture.root)
        try await waitUntil { (try? self.headSHA()) == self.fixture.root && self.loaded.context.undoOffer != nil }
        XCTAssertEqual(loaded.context.undoOffer?.operation, "git reset --hard")
    }

    func testHardResetAsksBeforeOverwritingAnUntrackedFile() async throws {
        try repo.write("feature.txt", "local")
        try await runReset(to: fixture.feature)
        try assertAskedAndPreserved("feature.txt")
    }

    /// A file only touched since the index last looked at it has stale stat data; git's dry run takes that for a change unless the index is refreshed first.
    func testHardResetDoesNotAskForATouchedButUnchangedFile() async throws {
        try repo.commit("shared", file: "shared.txt", contents: "a\n")
        try repo.git("switch", "-q", "-c", "target")
        let target = try repo.commit("shared changed", file: "shared.txt", contents: "b\n")
        try repo.git("switch", "-q", "main")
        let touched = repo.url.appendingPathComponent("shared.txt").path
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: touched)

        try await runReset(to: target)
        try await waitUntil { (try? self.headSHA()) == target }
        XCTAssertEqual(spy.losses, [])
    }

    func testHardResetOverwritesAnIgnoredFileWithoutAsking() async throws {
        try repo.write(".git/info/exclude", "feature.txt\n")
        try repo.write("feature.txt", "local")
        try await runReset(to: fixture.feature)
        try await waitUntil { (try? self.headSHA()) == self.fixture.feature }
        XCTAssertEqual(spy.losses, [])
    }

    func testHardResetAsksBeforeReplacingADirectoryContainingLocalFiles() async throws {
        try repo.write("feature.txt/local", "local")
        try await runReset(to: fixture.feature)
        try assertAskedAndPreserved("feature.txt/local")
    }

    func testHardResetAsksBeforeReplacingASymlinkInATargetPath() async throws {
        try repo.git("switch", "-q", "feature")
        let target = try repo.commit("nested file", file: "nested/tracked")
        try repo.git("switch", "-q", "main")
        try repo.write("outside/local", "local")
        let link = repo.url.appendingPathComponent("nested")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "outside")

        try await runReset(to: target)
        XCTAssertEqual(spy.losses, [.localChanges])
        XCTAssertEqual(try headSHA(), fixture.head)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "outside")
    }

    func testHardResetKeepsUnrelatedUntrackedAndIgnoredFilesWithoutAsking() async throws {
        try repo.write(".git/info/exclude", "ignored/\n")
        try repo.write("feature.txt.backup", "local")
        try repo.write("ignored/local", "local")

        try await runReset(to: fixture.feature)
        try await waitUntil { (try? self.headSHA()) == self.fixture.feature }
        XCTAssertEqual(spy.losses, [])
        XCTAssertEqual(try localContents("feature.txt.backup"), "local")
        XCTAssertEqual(try localContents("ignored/local"), "local")
    }

    func testHardResetKeepsLocalFilesBesideNewlyTrackedFilesWithoutAsking() async throws {
        try repo.git("switch", "-q", "feature")
        let target = try repo.commit("nested file", file: "shared/tracked")
        try repo.git("switch", "-q", "main")
        try repo.write("shared/local", "local")

        try await runReset(to: target)
        try await waitUntil { (try? self.headSHA()) == target }
        XCTAssertEqual(spy.losses, [])
        XCTAssertEqual(try localContents("shared/local"), "local")
    }

    func testHardResetAsksBeforeOverwritingADifferentlyCasedFile() async throws {
        guard (try? repo.git("config", "--bool", "core.ignoreCase")) == "true" else {
            throw XCTSkip("Fixture is on a case-sensitive filesystem.")
        }
        try repo.write("FEATURE.txt", "local")
        try await runReset(to: fixture.feature)
        try assertAskedAndPreserved("FEATURE.txt")
    }

    // MARK: Commits

    /// The previous tip is reachable only from an internal ref that the history does not show, so it counts as lost.
    func testCleanHardResetAsksBeforeLeavingThePreviousTipWithoutARef() async throws {
        let previous = try repo.commit("local only", file: "local.txt")
        try repo.git("update-ref", "refs/test-backup/internal", previous)
        try await runReset(to: ObjectName(try repo.git("rev-parse", "HEAD^")))
        XCTAssertEqual(spy.losses, [.commits])
        XCTAssertEqual(try headSHA(), previous, "no answer leaves the previous tip in place")
    }

    func testCleanHardResetWithPreviousTipKeptByAnotherRefRunsWithoutConfirmation() async throws {
        let previous = try repo.commit("local commit", file: "local.txt")
        loaded.loader.close()
        loaded = try await LoadedRepository(repo)
        reset = ResetUseCase(context: loaded.context)
        reset.delegate = spy
        let read = await loaded.state.repository.readCommit("HEAD^")
        let target = try XCTUnwrap(read)
        // The decision must see a ref created after the last read of the repository.
        try repo.git("tag", "keep-tip", previous)
        reset.reset(try loaded.ref("main"), to: target, mode: .hard)

        try await waitUntil { (try? self.headSHA()) == target.id }
        XCTAssertEqual(spy.losses, [])
        XCTAssertEqual(try repo.objectName("keep-tip"), previous)
    }

    func testCleanHardResetWithPreviousTipKeptByDetachedWorktreeRunsWithoutConfirmation() async throws {
        let previous = try repo.commit("local commit", file: "local.txt")
        let linked = repo.url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: linked) }
        try repo.git("worktree", "add", "--detach", linked.path, previous)
        let target = ObjectName(try repo.git("rev-parse", "HEAD^"))

        try await runReset(to: target)
        try await waitUntil { (try? self.headSHA()) == target }
        XCTAssertEqual(spy.losses, [])
        XCTAssertEqual(try repo.git("-C", linked.path, "rev-parse", "HEAD"), previous.rawValue)
    }

    // MARK: Soft

    /// A soft reset loses nothing, so it runs at once and can be undone.
    func testSoftResetRunsWithoutAskingAndCanBeUndone() async throws {
        try await runReset(to: fixture.tagged, mode: .soft)
        try await waitUntil { (try? self.headSHA()) == self.fixture.tagged && self.loaded.context.undoOffer != nil }
        XCTAssertEqual(spy.losses, [])
        XCTAssertEqual(loaded.context.undoOffer?.operation, "git reset --soft")
    }
}

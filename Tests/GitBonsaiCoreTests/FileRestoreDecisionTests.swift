import Foundation
import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// Restoring a commit's files asks only when local work at those paths would be lost; reverting a commit's changes to files writes all or nothing; saving a commit as a patch writes only where the delegate says.
@MainActor
final class FileRestoreDecisionTests: XCTestCase {
    private var repo: FixtureRepo!
    private var loaded: LoadedRepository!
    private var first: ObjectName!
    private var second: ObjectName!

    override func setUp() async throws {
        repo = try FixtureRepo()
        first = try repo.commit("first", contents: "one\n")
        try repo.write("gone.txt", "gone\n")
        second = try repo.commit("Second: change & remove!", contents: "two\n")
        try repo.git("rm", "-q", "gone.txt")
        try repo.git("commit", "-q", "-m", "remove gone")
        loaded = try await LoadedRepository(repo)
    }

    override func tearDown() async throws {
        loaded.loader.close()
        repo.remove()
    }

    private func read(_ file: String) throws -> String {
        try String(contentsOf: repo.url.appendingPathComponent(file), encoding: .utf8)
    }

    // MARK: Restoring files of a commit

    private func restore(_ paths: [String], of commit: ObjectName, _ spy: RestoreFilesSpy) async throws {
        await loaded.loader.refresh()
        let restore = RestoreFilesUseCase(context: loaded.context)
        restore.delegate = spy
        restore.restore(paths, of: try loaded.commit(commit))
    }

    func testRestoreWithoutLocalChangesDoesNotAsk() async throws {
        let spy = RestoreFilesSpy()
        try await restore(["file.txt"], of: first, spy)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(spy.changed, 1)
        XCTAssertEqual(try read("file.txt"), "one\n")
        XCTAssertTrue(spy.asked.isEmpty)
        XCTAssertTrue(spy.failures.isEmpty)
    }

    /// A file the commit deleted comes back as it was before the deletion.
    func testRestoreOfAFileTheCommitDeletedTakesItFromTheParent() async throws {
        let spy = RestoreFilesSpy()
        let removal = try repo.objectName("HEAD")
        try await restore(["gone.txt"], of: removal, spy)
        try await waitUntil { spy.changed == 1 }
        XCTAssertEqual(try read("gone.txt"), "gone\n")
        XCTAssertTrue(spy.asked.isEmpty)
    }

    func testRestoreOverALocalEditAsksAndKeepsTheEditOnNo() async throws {
        try repo.write("file.txt", "local\n")
        let spy = RestoreFilesSpy()
        try await restore(["file.txt"], of: first, spy)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(spy.asked.map { $0.map(\.revision) }, [[first]])
        XCTAssertEqual(spy.asked.map { $0.map(\.paths) }, [[["file.txt"]]])
        XCTAssertEqual(try read("file.txt"), "local\n")
    }

    func testRestoreOverALocalEditOverwritesItOnYes() async throws {
        try repo.write("file.txt", "local\n")
        let spy = RestoreFilesSpy()
        spy.overwrite = true
        try await restore(["file.txt"], of: first, spy)
        try await waitUntil { spy.changed == 1 }
        XCTAssertEqual(spy.asked.count, 1)
        XCTAssertEqual(try read("file.txt"), "one\n")
    }

    /// An untracked file at the path counts as local work too.
    func testRestoreOverAnUntrackedFileAsks() async throws {
        try repo.write("gone.txt", "untracked\n")
        let spy = RestoreFilesSpy()
        try await restore(["gone.txt"], of: second, spy)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(spy.asked.count, 1)
        XCTAssertEqual(try read("gone.txt"), "untracked\n")
    }

    // MARK: Reverting a commit's changes to files

    private func revert(_ paths: [String], of commit: ObjectName, _ spy: RevertFileChangesSpy) async throws {
        await loaded.loader.refresh()
        let revert = RevertFileChangesUseCase(context: loaded.context)
        revert.delegate = spy
        revert.revertChanges(of: try loaded.commit(commit), paths: paths)
    }

    /// The working tree gets the file as before the commit; HEAD and the index stay.
    func testRevertChangesWritesTheWorkingTreeOnly() async throws {
        let head = try repo.objectName("HEAD")
        let spy = RevertFileChangesSpy()
        try await revert(["file.txt"], of: second, spy)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(spy.changed, 1)
        XCTAssertEqual(try read("file.txt"), "one\n")
        XCTAssertEqual(try repo.objectName("HEAD"), head)
        XCTAssertEqual(try repo.git("status", "--porcelain"), " M file.txt")
        XCTAssertTrue(spy.failures.isEmpty)
    }

    /// A patch that does not apply over a local edit fails as a whole and leaves every file as it was.
    func testRevertChangesOverAnIncompatibleEditFailsAndWritesNothing() async throws {
        try repo.write("file.txt", "local\n")
        let spy = RevertFileChangesSpy()
        try await revert(["file.txt", "gone.txt"], of: second, spy)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.failed])
        XCTAssertEqual(spy.failures.count, 1)
        XCTAssertEqual(try read("file.txt"), "local\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo.url.appendingPathComponent("gone.txt").path))
    }

    // MARK: Saving a patch

    private func savePatch(of commit: ObjectName, _ spy: SavePatchSpy) throws {
        let save = SavePatchUseCase(repository: loaded.context.repository)
        save.delegate = spy
        save.savePatch(try loaded.commit(commit))
    }

    func testSavePatchSuggestsANameFromTheSubjectAndWritesNothingWithoutALocation() async throws {
        let spy = SavePatchSpy()
        try savePatch(of: second, spy)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.declined])
        XCTAssertEqual(spy.suggested, ["\(second.short)-second-change-remove.patch"])
        XCTAssertTrue(spy.failures.isEmpty)
    }

    func testSavePatchWritesTheCommitAsAPatch() async throws {
        let spy = SavePatchSpy()
        let url = repo.url.deletingLastPathComponent().appendingPathComponent("gitbonsai-\(UUID().uuidString).patch")
        defer { try? FileManager.default.removeItem(at: url) }
        spy.location = url
        try savePatch(of: second, spy)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.succeeded])
        let patch = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(patch.contains("Subject: [PATCH] Second: change & remove!"), patch)
        XCTAssertTrue(patch.contains("+two"), patch)
    }

    func testSavePatchReportsAFailedWrite() async throws {
        let spy = SavePatchSpy()
        spy.location = repo.url.appendingPathComponent("missing/folder/x.patch")
        try savePatch(of: second, spy)
        try await waitUntil { spy.outcomes.count == 1 }
        XCTAssertEqual(spy.outcomes, [.failed])
        XCTAssertEqual(spy.failures.count, 1)
    }
}

// MARK: - Spies

@MainActor
private final class RestoreFilesSpy: RestoreFilesDelegate {
    var overwrite = false
    private(set) var asked: [[RestoreSource]] = []
    private(set) var failures: [Error] = []
    private(set) var changed = 0
    private(set) var outcomes: [UseCaseOutcome] = []

    func restoreFilesShouldOverwrite(_ files: [RestoreSource]) async -> Bool {
        asked.append(files)
        return overwrite
    }

    func restoreFilesDidFail(_ error: Error) { failures.append(error) }
    func filesDidChange() { changed += 1 }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
private final class RevertFileChangesSpy: RevertFileChangesDelegate {
    private(set) var failures: [ActionRunner.Failure] = []
    private(set) var changed = 0
    private(set) var outcomes: [UseCaseOutcome] = []

    func revertFileChangesDidFail(_ failure: ActionRunner.Failure) { failures.append(failure) }
    func filesDidChange() { changed += 1 }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

@MainActor
private final class SavePatchSpy: SavePatchDelegate {
    var location: URL?
    private(set) var suggested: [String] = []
    private(set) var failures: [Error] = []
    private(set) var outcomes: [UseCaseOutcome] = []

    func savePatchLocation(for commit: Commit, suggestedName: String) async -> URL? {
        suggested.append(suggestedName)
        return location
    }

    func savePatchDidFail(_ error: Error) { failures.append(error) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

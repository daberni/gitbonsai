import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Actions run from their menu entries with a fake prompter: which ones ask first, what runs after yes and no, and that local operations leave an undo point.
@MainActor
final class UseCaseTests: XCTestCase {
    private var fixture: RepositoryFixture!
    private var tab: TabFixture!

    override func setUp() async throws {
        fixture = try RepositoryFixture()
        tab = TabFixture(fixture.repo)
        try await tab.load()
    }

    override func tearDown() async throws {
        tab.context.lifecycle.close()
        fixture.remove()
    }

    private func branchExists(_ name: String) -> Bool {
        (try? fixture.repo.git("rev-parse", "--verify", "-q", "refs/heads/\(name)")) != nil
    }

    private func headSHA() throws -> ObjectName { try fixture.repo.objectName("HEAD") }

    /// Lets an answered action run what it started; nothing it runs may happen after this.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(500)) }

    /// A branch checked out in another worktree only goes together with that worktree, after asking.
    func testDeletingABranchOfAnotherWorktreeAsksAndKeepsBothOnNo() async throws {
        let menu = tab.controller.sidebarMenu(for: .branch(try tab.ref("other")))
        try XCTUnwrap(menu.entry("Delete other…")).run()
        try await waitUntil { !self.tab.prompter.asked.isEmpty }
        try await settle()
        XCTAssertEqual(tab.prompter.asked, ["Delete Branch and Worktree?"])
        XCTAssertTrue(branchExists("other"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.worktreePath))
    }

    func testDeletingABranchOfAnotherWorktreeRemovesBothOnYesAndCanBeUndone() async throws {
        tab.prompter.replies = [.confirm]
        let menu = tab.controller.sidebarMenu(for: .branch(try tab.ref("other")))
        try XCTUnwrap(menu.entry("Delete other…")).run()
        try await waitUntil { !self.branchExists("other") && self.tab.context.repositoryContext.undoOffer != nil }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.worktreePath))
        XCTAssertEqual(tab.context.repositoryContext.undoOffer?.operation, "git branch -d")
        XCTAssertEqual(tab.prompter.reports, [])
    }

    /// Only a hard reset over uncommitted changes asks: those changes cannot come back.
    func testHardResetOverChangesAsksAndDoesNothingOnNo() async throws {
        try fixture.repo.write("three.txt", "uncommitted\n")
        await tab.model.loader.refresh()
        let menu = tab.controller.rowMenu(for: fixture.root)
        try XCTUnwrap(menu.entry("Hard – discard changes…")).run()
        try await waitUntil { !self.tab.prompter.asked.isEmpty }
        try await settle()
        XCTAssertEqual(tab.prompter.asked, ["Reset Branch and discard Changes?"])
        XCTAssertEqual(try headSHA(), fixture.head)
        XCTAssertNil(tab.context.repositoryContext.undoOffer)
    }

    func testHardResetOverChangesRunsOnYesWithAnUndoPoint() async throws {
        try fixture.repo.write("three.txt", "uncommitted\n")
        await tab.model.loader.refresh()
        tab.prompter.replies = [.confirm]
        let menu = tab.controller.rowMenu(for: fixture.root)
        try XCTUnwrap(menu.entry("Hard – discard changes…")).run()
        try await waitUntil { (try? self.headSHA()) == self.fixture.root && self.tab.context.repositoryContext.undoOffer != nil }
        XCTAssertEqual(tab.context.repositoryContext.undoOffer?.operation, "git reset --hard")
    }

    func testHardResetAsksBeforeOverwritingAnUntrackedFile() async throws {
        try fixture.repo.write("feature.txt", "local")
        try await assertHardResetPreserves("feature.txt")
    }

    /// A file only touched since the index last looked at it has stale stat data; git's dry run takes that for a change unless the index is refreshed first.
    func testHardResetDoesNotAskForATouchedButUnchangedFile() async throws {
        try fixture.repo.commit("shared", file: "shared.txt", contents: "a\n")
        try fixture.repo.git("switch", "-q", "-c", "target")
        let target = try fixture.repo.commit("shared changed", file: "shared.txt", contents: "b\n")
        try fixture.repo.git("switch", "-q", "main")
        let touched = fixture.repo.url.appendingPathComponent("shared.txt").path
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: touched)

        try await runHardReset(to: target)
        XCTAssertEqual(tab.prompter.asked, [])
        XCTAssertEqual(try headSHA(), target)
    }

    func testHardResetOverwritesAnIgnoredFileWithoutAsking() async throws {
        try fixture.repo.write(".git/info/exclude", "feature.txt\n")
        try fixture.repo.write("feature.txt", "local")

        try await runHardReset(to: fixture.feature)
        XCTAssertEqual(tab.prompter.asked, [])
        XCTAssertEqual(try headSHA(), fixture.feature)
    }

    func testHardResetAsksBeforeReplacingADirectoryContainingLocalFiles() async throws {
        try fixture.repo.write("feature.txt/local", "local")
        try await assertHardResetPreserves("feature.txt/local")
    }

    func testHardResetAsksBeforeReplacingASymlinkInATargetPath() async throws {
        try fixture.repo.git("switch", "-q", "feature")
        let target = try fixture.repo.commit("nested file", file: "nested/tracked")
        try fixture.repo.git("switch", "-q", "main")
        try fixture.repo.write("outside/local", "local")
        let link = fixture.repo.url.appendingPathComponent("nested")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "outside")
        try await tab.load()

        try await runHardReset(to: target)
        XCTAssertEqual(tab.prompter.asked, ["Reset Branch and discard Changes?"])
        XCTAssertEqual(try headSHA(), fixture.head)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "outside")
    }

    func testHardResetKeepsUnrelatedUntrackedAndIgnoredFilesWithoutAsking() async throws {
        try fixture.repo.write(".git/info/exclude", "ignored/\n")
        try fixture.repo.write("feature.txt.backup", "local")
        try fixture.repo.write("ignored/local", "local")

        try await runHardReset(to: fixture.feature)
        XCTAssertEqual(tab.prompter.asked, [])
        XCTAssertEqual(try headSHA(), fixture.feature)
        XCTAssertEqual(try localContents("feature.txt.backup"), "local")
        XCTAssertEqual(try localContents("ignored/local"), "local")
    }

    func testHardResetKeepsLocalFilesBesideNewlyTrackedFilesWithoutAsking() async throws {
        try fixture.repo.git("switch", "-q", "feature")
        let target = try fixture.repo.commit("nested file", file: "shared/tracked")
        try fixture.repo.git("switch", "-q", "main")
        try fixture.repo.write("shared/local", "local")
        try await tab.load()

        try await runHardReset(to: target)
        XCTAssertEqual(tab.prompter.asked, [])
        XCTAssertEqual(try headSHA(), target)
        XCTAssertEqual(try localContents("shared/local"), "local")
    }

    func testHardResetAsksBeforeOverwritingADifferentlyCasedFile() async throws {
        guard (try? fixture.repo.git("config", "--bool", "core.ignoreCase")) == "true" else {
            throw XCTSkip("Fixture is on a case-sensitive filesystem.")
        }
        try fixture.repo.write("FEATURE.txt", "local")
        try await assertHardResetPreserves("FEATURE.txt")
    }

    private func assertHardResetPreserves(_ relativePath: String) async throws {
        try await runHardReset(to: fixture.feature)
        XCTAssertEqual(tab.prompter.asked, ["Reset Branch and discard Changes?"])
        XCTAssertEqual(try headSHA(), fixture.head)
        XCTAssertEqual(try localContents(relativePath), "local")
        XCTAssertNil(tab.context.repositoryContext.undoOffer)
    }

    private func runHardReset(to target: ObjectName) async throws {
        await tab.model.loader.refresh()
        let menu = tab.controller.rowMenu(for: target)
        try XCTUnwrap(menu.entry("Hard – discard changes…")).run()
        try await waitUntil { !self.tab.prompter.asked.isEmpty || self.tab.context.repositoryContext.undoOffer != nil }
    }

    private func localContents(_ relativePath: String) throws -> String {
        try String(contentsOf: fixture.repo.url.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// A soft reset loses nothing, so it runs at once; the status line offers to undo it and names the published commits it rewrites.
    func testSoftResetRunsWithoutAskingAndCanBeUndone() async throws {
        let menu = tab.controller.rowMenu(for: fixture.tagged)
        try XCTUnwrap(menu.entry("Soft – keep changes staged")).run()
        try await waitUntil { (try? self.headSHA()) == self.fixture.tagged && self.tab.context.repositoryContext.undoOffer != nil }
        XCTAssertEqual(tab.prompter.asked, [])
        XCTAssertEqual(tab.context.repositoryContext.undoOffer?.operation, "git reset --soft")
    }

    /// Removing a worktree asks first; without an answer nothing is removed.
    func testRemovingAWorktreeAsksFirst() async throws {
        let other = try XCTUnwrap(tab.model.state.snapshot.worktrees.first { !$0.worktree.isMain })
        try XCTUnwrap(tab.controller.sidebarMenu(for: .worktree(other, isCurrent: false)).entry("Remove…")).run()
        try await waitUntil { !self.tab.prompter.asked.isEmpty }
        try await settle()
        XCTAssertEqual(tab.prompter.asked, ["Remove Worktree?"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.worktreePath))
    }
}

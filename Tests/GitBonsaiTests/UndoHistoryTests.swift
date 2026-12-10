import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// The status line's Undo: offered after a local write that moved HEAD, putting it back when pressed, and gone once HEAD moved on outside the app.
@MainActor
final class UndoHistoryTests: XCTestCase {
    private var fixture: RepositoryFixture!
    private var tab: TabFixture!
    private var undo: UndoButton!

    override func setUp() async throws {
        fixture = try RepositoryFixture()
        tab = TabFixture(fixture.repo)
        try await tab.load()
        undo = tab.controller.undo
    }

    override func tearDown() async throws {
        tab.context.lifecycle.close()
        fixture.remove()
    }

    private func head() throws -> ObjectName { try fixture.repo.objectName("HEAD") }

    /// Resets the branch one commit back through the tab's write gate, as the commit menu's reset does.
    private func resetOneBack() async throws {
        let worktree = tab.model.state.worktree
        try await tab.context.repositoryContext.write(undo: .reset(.keep), operation: "git reset --keep") { try await worktree.reset(to: "HEAD~1", mode: .keep) }
        undo.update()
        try await waitUntil { !self.undo.button.isHidden }
    }

    func testPressingUndoPutsHeadBack() async throws {
        let before = try head()
        try await resetOneBack()
        XCTAssertNotEqual(try head(), before)
        XCTAssertEqual(tab.context.repositoryContext.undoOffer?.operation, "git reset --keep")

        undo.button.performClick(nil)
        // A timeout falls through to the assertions, so a regression fails instead of being skipped.
        try? await waitUntil(timeout: .seconds(5)) { (try? self.head()) == before }
        XCTAssertEqual(try head(), before)
        XCTAssertTrue(undo.button.isHidden)
        XCTAssertEqual(tab.prompter.reports, [])
    }

    func testOfferIsWithdrawnOnceHeadMovedOutsideTheApp() async throws {
        try await resetOneBack()
        _ = try fixture.repo.commit("made in a terminal", file: "terminal.txt")
        undo.update()
        try? await waitUntil(timeout: .seconds(5)) { self.undo.button.isHidden }
        XCTAssertTrue(undo.button.isHidden)
        XCTAssertNil(tab.context.repositoryContext.undoOffer)
    }

    /// A pull moves the branch like a merge does, so it can be taken back the same way.
    func testPullOffersUndo() async throws {
        try fixture.repo.git("reset", "-q", "--keep", "HEAD~1")
        let behind = try head()
        await tab.model.loader.refresh()
        let pulled = await tab.controller.pull.invoke(PullVariant(mode: .fastForwardOnly))
        XCTAssertTrue(pulled)
        XCTAssertEqual(try head(), fixture.head)
        undo.update()
        try await waitUntil { !self.undo.button.isHidden }

        undo.button.performClick(nil)
        try? await waitUntil(timeout: .seconds(5)) { (try? self.head()) == behind }
        XCTAssertEqual(try head(), behind)
        XCTAssertEqual(tab.prompter.reports, [])
    }

    /// A branch checked out nowhere moves as a ref; Undo puts the ref back.
    func testPullingABranchCheckedOutNowhereOffersUndo() async throws {
        try fixture.repo.git("update-ref", "refs/heads/feature", fixture.root)
        await tab.model.loader.refresh()
        await tab.controller.pull.pullBranch(try tab.ref("feature"))
        XCTAssertEqual(try fixture.repo.objectName("feature"), fixture.feature)
        XCTAssertNotNil(tab.context.repositoryContext.undoOffer)
    }
}

import GitEngine
import XCTest
@testable import GitBonsai

/// The status line's Undo: offered after a local write that moved HEAD, putting it back when pressed, and gone once HEAD moved on outside the app.
@MainActor
final class UndoHistoryTests: XCTestCase {
    private var fixture: MenuFixtureRepo!
    private var tab: TabFixture!
    private var undo: UndoHistory!

    override func setUp() async throws {
        fixture = try MenuFixtureRepo()
        tab = TabFixture(fixture.repo)
        try await tab.load()
        undo = UndoHistory(context: tab.context)
    }

    override func tearDown() async throws {
        tab.context.lifecycle.close()
        fixture.remove()
    }

    private func head() throws -> ObjectName { try fixture.repo.objectName("HEAD") }

    /// Resets the branch one commit back through the tab's write gate, as the commit menu's reset does.
    private func resetOneBack() async throws {
        let worktree = tab.model.worktree
        try await tab.model.write(undo: .reset(.keep), operation: "git reset --keep") { try await worktree.reset(to: "HEAD~1", mode: .keep) }
        undo.update()
        try await waitUntil { !self.undo.button.isHidden }
    }

    func testPressingUndoPutsHeadBack() async throws {
        let before = try head()
        try await resetOneBack()
        XCTAssertNotEqual(try head(), before)
        XCTAssertEqual(tab.model.undoOffer?.operation, "git reset --keep")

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
        XCTAssertNil(tab.model.undoOffer)
    }
}

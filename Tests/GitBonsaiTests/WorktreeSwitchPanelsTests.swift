import System
import XCTest
import GitEngine
@testable import GitBonsai

/// The panel models belong to one worktree: a tab that shows another one hands its panels new models, so no read goes to the worktree shown before.
@MainActor
final class WorktreeSwitchPanelsTests: XCTestCase {
    func testSwitchingWorktreeGivesPanelsModelsOfTheNewOne() async throws {
        let repo = try FixtureRepo(name: "switch-panels")
        let linkedPath = repo.url.deletingLastPathComponent().appendingPathComponent("switch-panels-linked-\(UUID().uuidString)").path
        defer { repo.remove(); try? FileManager.default.removeItem(atPath: linkedPath) }
        try repo.commit("first")
        try repo.git("worktree", "add", "-q", "-b", "other", linkedPath)
        let fixture = TabFixture(repo)
        let controller = RepositoryViewController(context: fixture.context)
        let window = Snapshot.window(for: controller.view, size: CGSize(width: 1200, height: 500), appearance: .aqua)
        defer { window.close() }
        fixture.model.load()
        try await waitUntil { !fixture.model.isLoading }
        let linked = try XCTUnwrap(fixture.model.snapshot.worktree(at: FilePath(linkedPath))?.worktree)
        let shownBefore = controller.detail.model.worktree.path

        controller.switchWorktree(to: linked)

        XCTAssertNotEqual(shownBefore, linked.path)
        XCTAssertEqual(controller.detail.model.worktree.path, linked.path)
        XCTAssertEqual(controller.diff.model.worktree.path, linked.path)
    }
}

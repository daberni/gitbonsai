import GitBonsaiTestSupport
import AppKit
import XCTest
import GitEngine
@testable import GitBonsai
@testable import GitBonsaiCore

/// A refresh keeps the graph's sideways scroll; only choosing another commit reveals its node.
@MainActor
final class GraphScrollReloadTests: XCTestCase {
    func testRefreshKeepsTheSidewaysScroll() async throws {
        let repo = try FixtureRepo(name: "graph-scroll-reload")
        defer { repo.remove() }
        try repo.commit("Root")
        for index in 0..<10 {
            _ = try repo.git("checkout", "-q", "-b", "side-\(index)", "main")
            try repo.commit("Side \(index)", file: "side-\(index).txt", contents: "\(index)\n")
        }
        _ = try repo.git("checkout", "-q", "main")
        let fixture = TabFixture(repo)
        let controller = fixture.controller
        let window = Snapshot.window(for: controller.view, size: CGSize(width: 1200, height: 500), appearance: .aqua)
        defer { window.close() }
        fixture.model.loader.load()
        try await waitUntil { !fixture.model.loader.isLoading && fixture.model.state.history.commitCount > 0 }
        let history = controller.history
        let lanes = fixture.model.state.history.maxLaneCount
        XCTAssertGreaterThan(lanes, Theme.Graph.maxVisibleLanes, "the graph must be wider than its column")
        history.columnsController.reveal(lane: lanes - 1)
        let scrolled = history.columnsController.columns.graphScrollX
        XCTAssertGreaterThan(scrolled, 0)

        await fixture.model.loader.refresh()
        XCTAssertEqual(history.columnsController.columns.graphScrollX, scrolled, "a refresh keeps the user's sideways scroll")
    }
}

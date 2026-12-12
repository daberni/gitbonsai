import XCTest
@testable import GitBonsai

/// How far the graph scrolls sideways to show a selected commit's node.
@MainActor
final class GraphRevealTests: XCTestCase {
    private let G = Theme.Graph.self

    private func columns(scrollX: CGFloat) -> HistoryColumns {
        var columns = HistoryColumns.standard
        columns.graph = 160
        columns.graphContentWidth = G.firstLane + 20 * G.lane
        columns.graphScrollX = scrollX
        return columns
    }

    private func centre(_ lane: Int) -> CGFloat { G.firstLane + CGFloat(lane) * G.lane }

    func testNodeInViewKeepsTheScroll() {
        XCTAssertEqual(columns(scrollX: 100).graphScrollX(revealing: 6), 100)
    }

    func testNodeRightOfTheViewScrollsToTheCentre() {
        let scroll = columns(scrollX: 0).graphScrollX(revealing: 10)
        XCTAssertEqual(scroll + (160 - G.barInset) / 2, centre(10))
    }

    func testNodeLeftOfTheViewScrollsToTheCentre() {
        let scroll = columns(scrollX: 400).graphScrollX(revealing: 10)
        XCTAssertEqual(scroll + (160 - G.barInset) / 2, centre(10))
    }

    func testNodeUnderTheEdgeMarginScrollsToTheCentre() {
        let scrollX = centre(10) - G.nodeRadius - G.revealMargin + 1
        XCTAssertEqual(columns(scrollX: scrollX).graphScrollX(revealing: 10) + (160 - G.barInset) / 2, centre(10))
    }

    func testScrollStaysInsideTheGraph() {
        XCTAssertEqual(columns(scrollX: 300).graphScrollX(revealing: 0), 0)
        let maxScroll = G.firstLane + 20 * G.lane - 160
        XCTAssertEqual(columns(scrollX: 0).graphScrollX(revealing: 19), maxScroll)
    }
}

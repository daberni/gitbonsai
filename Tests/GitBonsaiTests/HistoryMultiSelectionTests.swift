import AppKit
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// The working directory joins a ⌘-click selection only as the partner of one commit, which compares that commit with the working tree.
final class HistoryMultiSelectionTests: XCTestCase {
    func testWorkingDirectoryPairsWithOneCommit() {
        var selection = HistoryMultiSelection()
        let rows = selection.rows(afterClickOn: 3, flags: .command, selected: [0], lastSelected: 0, wipRow: 0)
        XCTAssertEqual(rows, [0, 3])
    }

    func testWorkingDirectoryLeavesALargerSelection() {
        var selection = HistoryMultiSelection()
        let rows = selection.rows(afterClickOn: 5, flags: .command, selected: [0, 3], lastSelected: 3, wipRow: 0)
        XCTAssertEqual(rows, [3, 5])
    }

    func testShiftRangeFromTheWorkingDirectoryLeavesItOut() {
        var selection = HistoryMultiSelection()
        let rows = selection.rows(afterClickOn: 2, flags: .shift, selected: [0], lastSelected: 0, wipRow: 0)
        XCTAssertEqual(rows, [1, 2])
    }
}

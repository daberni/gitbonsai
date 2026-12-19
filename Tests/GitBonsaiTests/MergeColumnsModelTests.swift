@testable import GitBonsai
import XCTest

/// A side column reads as its diff against the base: the rows a change shows on one side.
final class MergeColumnsModelTests: XCTestCase {
    private func kinds(_ base: [String], _ side: [String]) -> [String] {
        MergeColumnsModel.diff(from: base, to: side).map { row in
            switch row.1 {
            case .context: " " + row.0
            case .added: "+" + row.0
            case .removed: "-" + row.0
            }
        }
    }

    func testADeletionShowsTheRemovedBaseLines() {
        XCTAssertEqual(kinds(["a", "b", "c"], ["a"]), [" a", "-b", "-c"])
        XCTAssertEqual(kinds(["a", "b"], []), ["-a", "-b"])
    }

    func testAChangedLineIsRemovedThenAdded() {
        XCTAssertEqual(kinds(["a", "b", "c"], ["a", "B", "c"]), [" a", "-b", "+B", " c"])
    }

    func testAnAdditionKeepsTheBaseAround() {
        XCTAssertEqual(kinds(["a", "c"], ["a", "b", "c", "d"]), [" a", "+b", " c", "+d"])
        XCTAssertEqual(kinds([], ["x"]), ["+x"])
    }
}

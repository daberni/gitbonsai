import XCTest
@testable import GitBonsai

/// Which hunk header stays pinned at the top of the diff, and where.
final class StickyHeaderLayoutTests: XCTestCase {
    /// A notice above three hunks of 100, 50 and 200 points with 30-point headers.
    private let offsets: [CGFloat] = [20, 120, 170]
    private let end: CGFloat = 370
    private let header: CGFloat = 30

    private func pin(_ top: CGFloat) -> StickyHeaderLayout.Pin? {
        StickyHeaderLayout.pin(top: top, offsets: offsets, end: end, headerHeight: header)
    }

    func testNothingIsPinnedWhileAHunkStartsAtTheTop() {
        XCTAssertNil(pin(20))
        XCTAssertNil(pin(120), "a jump puts the hunk's own header at the top")
    }

    func testNothingIsPinnedAboveTheFirstHunk() {
        XCTAssertNil(pin(0))
        XCTAssertNil(pin(19))
    }

    func testTheHunkAtTheTopKeepsItsHeaderThere() {
        XCTAssertEqual(pin(50), StickyHeaderLayout.Pin(section: 0, y: 50))
        XCTAssertEqual(pin(250), StickyHeaderLayout.Pin(section: 2, y: 250))
    }

    func testTheNextHeaderPushesThePinnedOneUp() {
        XCTAssertEqual(pin(90), StickyHeaderLayout.Pin(section: 0, y: 90), "touching the next header")
        XCTAssertEqual(pin(100), StickyHeaderLayout.Pin(section: 0, y: 90))
        XCTAssertEqual(pin(119), StickyHeaderLayout.Pin(section: 0, y: 90))
    }

    func testTheLastHunkIsPushedOutByTheEnd() {
        XCTAssertEqual(pin(360), StickyHeaderLayout.Pin(section: 2, y: 340))
        XCTAssertNil(pin(370))
    }

    func testNoHunks() {
        XCTAssertNil(StickyHeaderLayout.pin(top: 10, offsets: [], end: 0, headerHeight: header))
        XCTAssertEqual(StickyHeaderLayout.section(at: 10, offsets: []), 0)
    }

    func testSectionAtTheBoundaries() {
        XCTAssertEqual(StickyHeaderLayout.section(at: 0, offsets: offsets), 0)
        XCTAssertEqual(StickyHeaderLayout.section(at: 119.5, offsets: offsets), 0)
        XCTAssertEqual(StickyHeaderLayout.section(at: 120, offsets: offsets), 1)
        XCTAssertEqual(StickyHeaderLayout.section(at: 170, offsets: offsets), 2)
        XCTAssertEqual(StickyHeaderLayout.section(at: 1000, offsets: offsets), 2)
        XCTAssertEqual(StickyHeaderLayout.section(at: 5, offsets: [0, 0, 10]), 1, "the last of hunks sharing an offset")
    }
}

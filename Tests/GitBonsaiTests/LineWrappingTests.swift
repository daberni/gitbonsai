import AppKit
import CodeEditTextView
import TextViewerModel
import XCTest
@testable import GitBonsai

/// Wrapped lines: counted heights against CodeEditTextView's own layout, and what scrolls to them. `WrappedDiffTests` covers them in a tab.
@MainActor
final class LineWrappingTests: XCTestCase {
    private static let sentence = "The quick brown fox jumps over the lazy dog, again and again; then it rests. "

    private static let lines = [
        "short", "",
        String(repeating: sentence, count: 4),
        "\t\tif value.isEmpty { return String(repeating: \"x\", count: 12) } // " + sentence,
        "a\tb\tc\t" + sentence,
        String(repeating: "\t", count: 20) + sentence,
        String(repeating: "x", count: 500),
        "word " + String(repeating: "y", count: 260) + " word",
        "Größenänderung übermäßig langer Zeilen – " + sentence,
        "Façade naïve « déjà vu » ÀÉÎÕÜ " + sentence + sentence,
        "emoji 👩‍💻 in the 🎉 middle " + sentence + sentence,
        String(repeating: "中文字符很长的一行", count: 20),
        "https://example.com/a/very/long/path?query=value&other=" + String(repeating: "abc_def-", count: 30),
        String(repeating: "z", count: 40) + String(repeating: " ", count: 120),
        "non\u{00A0}breaking\u{00A0}space " + sentence + sentence,
        "€ and $ + ~ ^ | < > = ` ´ ¨ " + sentence + sentence,
        "\tcall(argument)\t// tab in the middle",
        String(repeating: "minified(a,b);x=y+z|w;", count: 60),
        "0123456789 " + String(repeating: "q", count: 130) + "-" + String(repeating: "r", count: 90) + " s",
        String(repeating: "minified(a,b);x=y+z|w;", count: 90) + "\u{00A0}é" + String(repeating: "if(a)b();", count: 200) + "👩‍💻e\u{0301}" + String(repeating: "q.w,", count: 300),
        String(repeating: "很长,", count: 400) + String(repeating: "ü", count: 700) + "\t" + String(repeating: "call(x);", count: 100),
        "end",
    ]

    private func viewer(width: CGFloat, height: CGFloat, lines: [String]) -> (TextViewer, NSWindow) {
        let viewer = TextViewer()
        viewer.wrapsLines = true
        let window = Snapshot.window(for: viewer, size: CGSize(width: width, height: height), appearance: .aqua)
        viewer.show(.init(document: TextDocument(lines: lines), language: nil))
        settle(viewer)
        return (viewer, window)
    }

    private func settle(_ viewer: TextViewer) {
        viewer.window?.layoutIfNeeded()
        viewer.textView.updateFrameIfNeeded()
        viewer.textView.layoutManager.layoutLines()
    }

    private func laidOutRows(_ viewer: TextViewer) -> [Int] {
        (0..<viewer.linePositions.lineCount).map { viewer.textView.layoutManager.textLineForIndex($0)?.data.lineFragments.count ?? 0 }
    }

    /// The counted rows are only worth something if the text view breaks lines at the same places.
    func testCountedRowsAreTheRowsLaidOut() throws {
        let (viewer, window) = viewer(width: 500, height: 8000, lines: Self.lines)
        defer { window.close() }
        for width in stride(from: CGFloat(260), through: 1100, by: 37) {
            window.setContentSize(CGSize(width: width, height: 8000))
            settle(viewer)
            let counted = (0..<Self.lines.count).map(viewer.linePositions.rowCount(ofLine:))
            XCTAssertEqual(counted, laidOutRows(viewer), "at \(width)")
            XCTAssertEqual(viewer.textView.layoutManager.lineStorage.height, viewer.linePositions.height, accuracy: 2, "at \(width)")
        }
    }

    func testRowsEndWithinTheViewAndRangesFollowThem() throws {
        let (viewer, window) = viewer(width: 500, height: 2000, lines: Self.lines)
        defer { window.close() }
        let document = try XCTUnwrap(viewer.content?.document)
        let line = try XCTUnwrap(viewer.visibleLines().first { $0.line == 2 })
        let rows = line.rows
        XCTAssertGreaterThan(rows.count, 2)
        XCTAssertEqual(rows.map(\.range.length).reduce(0, +), document.range(ofLine: 2).length)
        XCTAssertEqual(rows[0].y, line.y)
        for (above, below) in zip(rows, rows.dropFirst()) {
            XCTAssertEqual(below.y, above.y + above.height, accuracy: 0.01)
            XCTAssertEqual(below.range.location, NSMaxRange(above.range))
        }
        let edge = viewer.scroll.frame.maxX
        for row in rows {
            let end = try XCTUnwrap(viewer.x(of: NSMaxRange(row.range), in: row))
            XCTAssertLessThanOrEqual(end, edge)
            XCTAssertLessThanOrEqual(row.fragment.width, edge, "the fragment ends with its row")
        }
        // Two characters on either side of a break cover the end of one row and the start of the next.
        let across = viewer.rects(of: NSRange(location: rows[1].range.location - 2, length: 4), in: rows)
        XCTAssertEqual(across.map(\.minY), [rows[0].y, rows[1].y])
        XCTAssertEqual(across.last?.minX, viewer.x(of: rows[1].range.location, in: rows[1]))
    }

    func testAnotherWidthRewrapsAndKeepsTheTopLine() throws {
        let long = (0..<400).map { "\($0) " + Self.sentence + Self.sentence }
        let (viewer, window) = viewer(width: 900, height: 400, lines: long)
        defer { window.close() }
        XCTAssertFalse(viewer.scroll.hasHorizontalScroller)
        viewer.scrollToTop(line: 200, resettingSideways: false)
        XCTAssertEqual(viewer.topLine, 200)
        let wide = viewer.contentHeight
        var rewraps = 0
        viewer.onRewrap = { rewraps += 1 }

        window.setContentSize(CGSize(width: 420, height: 400))
        settle(viewer)
        XCTAssertGreaterThan(viewer.contentHeight, wide)
        XCTAssertGreaterThan(rewraps, 0)
        XCTAssertEqual(viewer.topLine, 200)
        XCTAssertEqual(try XCTUnwrap(viewer.visibleLines().first { $0.line == 200 }).y, viewer.scroll.frame.minY, accuracy: 1, "the line itself is at the top")
        XCTAssertLessThanOrEqual(viewer.textView.frame.width, viewer.scroll.contentView.bounds.width, "nothing to scroll sideways")

        viewer.wrapsLines = false
        settle(viewer)
        XCTAssertEqual(viewer.contentHeight, 400 * Theme.TextViewer.lineHeight)
        XCTAssertEqual(viewer.topLine, 200)
        XCTAssertTrue(viewer.scroll.hasHorizontalScroller)
        XCTAssertGreaterThan(viewer.textView.frame.width, viewer.scroll.contentView.bounds.width)
        XCTAssertEqual(viewer.textView.layoutManager.lineStorage.height, viewer.contentHeight, accuracy: 1)
    }

    /// As in a minified file: the last rows are as reachable as those of any line.
    func testTheLastOfThousandsOfRowsIsReachable() throws {
        let (viewer, window) = viewer(width: 500, height: 400, lines: ["short", String(repeating: "minified(a,b);", count: 20_000) + "needle", "end"])
        defer { window.close() }
        XCTAssertGreaterThan(viewer.linePositions.rowCount(ofLine: 1), 4_000)
        XCTAssertEqual(laidOutRows(viewer)[1], viewer.linePositions.rowCount(ofLine: 1))

        viewer.search("needle")
        settle(viewer)
        let match = try XCTUnwrap(viewer.find?.matches.first)
        let line = try XCTUnwrap(viewer.visibleLines().first)
        XCTAssertEqual(line.line, 1)
        XCTAssertFalse(try XCTUnwrap(line.rows.first).endsLine)
        let last = try XCTUnwrap(line.rows.last)
        XCTAssertTrue(last.endsLine)
        XCTAssertEqual(NSMaxRange(last.range), NSMaxRange(match))
        XCTAssertEqual(viewer.rects(of: match, in: line.rows).reduce(0) { $0 + $1.width }, 6 * NSAttributedString(string: "0", attributes: [.font: Theme.mono]).size().width, accuracy: 0.5)
        XCTAssertEqual(last.y + last.height, viewer.scroll.frame.minY - viewer.topOffset + viewer.linePositions.y(ofLine: 2), accuracy: 1)
    }

    func testGoToLineAndFindReachWhatWasNeverLaidOut() throws {
        var long = (0..<2000).map { "\($0) " + Self.sentence + Self.sentence }
        long[1500] = String(repeating: Self.sentence, count: 40) + "needle"
        let (viewer, window) = viewer(width: 500, height: 400, lines: long)
        defer { window.close() }
        viewer.goToLine(1200)
        settle(viewer)
        let line = try XCTUnwrap(viewer.visibleLines().first { $0.line == 1200 })
        XCTAssertEqual(line.y, viewer.bounds.midY, accuracy: 2 * Theme.TextViewer.lineHeight)

        viewer.search("needle")
        settle(viewer)
        let match = try XCTUnwrap(viewer.find?.matches.first)
        let row = try XCTUnwrap(viewer.textView.layoutManager.rectForOffset(match.location))
        XCTAssertTrue(viewer.scroll.contentView.bounds.contains(CGPoint(x: row.minX, y: row.midY)), "the last row of a line taller than the view")
        XCTAssertEqual(viewer.scroll.contentView.bounds.minX, 0)
    }

    func testAHugeFileLaysOutOnlyWhatIsVisible() throws {
        let (viewer, window) = viewer(width: 500, height: 400, lines: (0..<20_000).map { "\($0) " + Self.sentence + Self.sentence })
        defer { window.close() }
        viewer.scrollToTop(line: 15_000, resettingSideways: false)
        settle(viewer)
        XCTAssertEqual(viewer.topLine, 15_000)
        XCTAssertLessThan(laidOutRows(viewer).count { $0 > 0 }, 200)
    }
}

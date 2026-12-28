import GitBonsaiCore
import AppKit
import TextViewerModel
import XCTest
@testable import GitBonsai

@MainActor
final class TextViewerLinesTests: XCTestCase {
    /// An emoji from a fallback font makes its line a fraction of a point taller; the gutter and the washes must still reach every line below it.
    func testEveryLineInViewIsFoundBelowALineWithAnEmoji() throws {
        let viewer = TextViewer()
        let window = Snapshot.window(for: viewer, size: CGSize(width: 600, height: 900), appearance: .aqua)
        defer { window.close() }
        let lines = (0..<36).map { $0 == 6 ? "| Term | ⚠️ note |" : "row \($0)" }
        viewer.show(.init(document: TextDocument(lines: lines), language: nil))
        viewer.layoutSubtreeIfNeeded()
        viewer.textView.updateFrameIfNeeded()
        XCTAssertEqual(viewer.visibleLines().map(\.line), Array(lines.indices))
    }
}

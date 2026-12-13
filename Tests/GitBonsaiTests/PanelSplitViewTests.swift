import AppKit
import XCTest
@testable import GitBonsai

/// The history runs underneath both panels; whatever moves a divider, it keeps the full width and learns the panels' widths as its insets.
@MainActor
final class PanelSplitViewTests: XCTestCase {
    func testMovingTheSidebarDividerKeepsTheHistoryUnderneathAndUpdatesItsInsets() {
        let sidebar = NSView()
        let history = NSView()
        let split = PanelSplitView(sidebar: sidebar, history: history, detail: NSView())
        var insets: (leading: CGFloat, trailing: CGFloat) = (0, 0)
        split.onHistoryInsets = { leading, trailing in insets = (leading, trailing) }
        split.frame = NSRect(x: 0, y: 0, width: 1400, height: 600)
        split.layoutSubtreeIfNeeded()
        let position = Theme.Sidebar.widths.lowerBound + Theme.Space.xl

        split.setPosition(position, ofDividerAt: 0)

        XCTAssertEqual(history.frame.minX, 0)
        XCTAssertEqual(history.frame.width, split.bounds.width)
        XCTAssertEqual(insets.leading, sidebar.frame.maxX + split.dividerThickness)
    }

    func testMovingTheDetailDividerKeepsTheHistoryUnderneathAndUpdatesItsInsets() {
        let detail = NSView()
        let history = NSView()
        let split = PanelSplitView(sidebar: NSView(), history: history, detail: detail)
        var insets: (leading: CGFloat, trailing: CGFloat) = (0, 0)
        split.onHistoryInsets = { leading, trailing in insets = (leading, trailing) }
        split.frame = NSRect(x: 0, y: 0, width: 1400, height: 600)
        split.layoutSubtreeIfNeeded()

        split.setPosition(split.bounds.width - Theme.Detail.widths.upperBound, ofDividerAt: 1)

        XCTAssertEqual(history.frame.width, split.bounds.width)
        XCTAssertEqual(insets.trailing, split.bounds.width - detail.frame.minX + split.dividerThickness)
    }

    /// Empty glass belongs to its panel: a click there must not reach the history row underneath and select a commit.
    func testAClickOnEmptyPanelGlassStaysWithThePanel() {
        let sidebar = GlassPanelView(content: NSView(), side: .leading)
        let detail = GlassPanelView(content: NSView(), side: .trailing)
        let history = NSView()
        let split = PanelSplitView(sidebar: sidebar, history: history, detail: detail)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1400, height: 600))
        container.addSubview(split)
        split.frame = container.bounds
        split.layoutSubtreeIfNeeded()

        for panel in [sidebar, detail] {
            let hit = split.hitTest(NSPoint(x: panel.frame.midX, y: panel.frame.midY))
            XCTAssertTrue(hit.map { $0 === panel || $0.isDescendant(of: panel) } ?? false, "hit \(String(describing: hit))")
        }
    }
}

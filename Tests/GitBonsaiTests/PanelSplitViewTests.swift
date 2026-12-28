import AppKit
import XCTest
@testable import GitBonsai

/// The history runs underneath both panels; whatever moves a divider, it keeps the full width and learns the panels' widths as its insets.
@MainActor
final class PanelSplitViewTests: XCTestCase {
    func testDraggingTheDetailDividerResizesTheDetailPanelAndTheHistoryInsets() throws {
        let (split, window, panels) = makeSplit()
        var insets: (leading: CGFloat, trailing: CGFloat) = (0, 0)
        split.onHistoryInsets = { leading, trailing in insets = (leading, trailing) }
        let divider = divider(leftOf: panels.detail)
        let start = NSPoint(x: divider.midX, y: divider.midY)

        XCTAssertTrue(split.hitTest(split.convert(start, to: split.superview)) === split, "the detail divider must be grabbable")
        try drag(split, in: window, from: start, by: -Theme.Space.xl * 2)

        XCTAssertEqual(panels.detail.frame.width, Theme.Detail.defaultWidth + Theme.Space.xl * 2)
        XCTAssertEqual(panels.history.frame.width, split.bounds.width)
        XCTAssertEqual(insets.trailing, split.bounds.width - panels.detail.frame.minX + Theme.Panels.divider)
    }

    func testDraggingTheSidebarDividerResizesTheSidebar() throws {
        let (split, window, panels) = makeSplit()
        let divider = divider(rightOf: panels.sidebar)

        try drag(split, in: window, from: NSPoint(x: divider.midX, y: divider.midY), by: Theme.Space.xl)

        XCTAssertEqual(panels.sidebar.frame.width, Theme.Sidebar.defaultWidth + Theme.Space.xl)
    }

    /// Past half its minimum width a panel collapses and keeps the width it had before the drag; only its toggle brings it back.
    func testDraggingADividerPastHalfTheMinimumCollapsesThePanelAndKeepsItsWidth() throws {
        let (split, window, panels) = makeSplit()
        let divider = divider(leftOf: panels.detail)

        try drag(split, in: window, from: NSPoint(x: divider.midX, y: divider.midY), by: Theme.Detail.defaultWidth - Theme.Detail.widths.lowerBound / 2 + 1)

        XCTAssertFalse(split.showsDetail)
        XCTAssertEqual(split.widths.detail, Theme.Detail.defaultWidth)
        XCTAssertFalse(split.hitTest(NSPoint(x: split.bounds.width - 1, y: divider.midY)) === split, "a collapsed panel has no divider to grab")
    }

    /// The width is saved once, when the drag ends, not on every move.
    func testADividerDragSavesTheWidthOnlyOnRelease() throws {
        let (split, window, panels) = makeSplit()
        var saves = 0
        split.widths.onChange = { saves += 1 }
        let divider = divider(rightOf: panels.sidebar)
        let start = NSPoint(x: divider.midX, y: divider.midY)
        func event(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: split.convert(NSPoint(x: x, y: start.y), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }

        split.mouseDown(with: try event(.leftMouseDown, start.x))
        split.mouseDragged(with: try event(.leftMouseDragged, start.x + 10))
        split.mouseDragged(with: try event(.leftMouseDragged, start.x + 20))
        XCTAssertEqual(saves, 0)
        split.mouseUp(with: try event(.leftMouseUp, start.x + 20))

        XCTAssertEqual(saves, 1)
        XCTAssertEqual(split.widths.sidebar, Theme.Sidebar.defaultWidth + 20)
    }

    private func divider(rightOf sidebar: NSView) -> NSRect { NSRect(x: sidebar.frame.maxX, y: 0, width: Theme.Panels.divider, height: sidebar.frame.height) }
    private func divider(leftOf detail: NSView) -> NSRect { NSRect(x: detail.frame.minX - Theme.Panels.divider, y: 0, width: Theme.Panels.divider, height: detail.frame.height) }

    private func makeSplit() -> (PanelSplitView, NSWindow, (sidebar: NSView, history: NSView, detail: NSView)) {
        let panels = (sidebar: NSView(), history: NSView(), detail: NSView())
        let split = PanelSplitView(sidebar: panels.sidebar, history: panels.history, detail: panels.detail)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1400, height: 600))
        window.contentView = container
        container.addSubview(split)
        split.frame = container.bounds
        return (split, window, panels)
    }

    private func drag(_ split: PanelSplitView, in window: NSWindow, from start: NSPoint, by dx: CGFloat) throws {
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: split.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let end = NSPoint(x: start.x + dx, y: start.y)
        split.mouseDown(with: try event(.leftMouseDown, start))
        split.mouseDragged(with: try event(.leftMouseDragged, end))
        split.mouseUp(with: try event(.leftMouseUp, end))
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

import AppKit
import Carbon.HIToolbox
import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Shift with the arrow keys selects in the history as a ⇧-click does: the working directory pairs with exactly one commit.
@MainActor
final class HistoryKeySelectionTests: XCTestCase {
    func testShiftArrowPairsTheWorkingDirectoryWithOneCommit() async throws {
        let repo = try FixtureRepo()
        defer { repo.remove() }
        for index in 1...4 { try repo.commit("commit \(index)", file: "a.txt", contents: "\(index)\n") }
        try repo.write("a.txt", "changed\n")
        let tab = TabFixture(repo)
        defer { tab.context.lifecycle.close() }
        try await tab.load()
        let window = Snapshot.window(for: tab.controller.view, size: CGSize(width: 1000, height: 600), appearance: .aqua)
        defer { window.close() }
        let history = tab.controller.history
        history.select(row: 0, scroll: true)
        XCTAssertTrue(tab.isWorkingDirectorySelected)
        window.makeFirstResponder(history.tableView)

        try press(kVK_DownArrow, "\u{F701}", in: history.tableView)
        XCTAssertEqual(history.selectedRows, [0, 1])
        try press(kVK_DownArrow, "\u{F701}", in: history.tableView)
        XCTAssertEqual(history.selectedRows, [1, 2])
        try press(kVK_DownArrow, "\u{F701}", in: history.tableView)
        XCTAssertEqual(history.selectedRows, [1, 2, 3])
    }

    private func press(_ keyCode: Int, _ characters: String, in table: NSTableView) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift, .function, .numericPad], timestamp: 0, windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(keyCode)))
        table.keyDown(with: event)
    }
}

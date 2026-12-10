import AppKit
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

final class TabSwitchingTests: XCTestCase {
    func testSwitchingNeedsAnotherTab() {
        XCTAssertEqual(TabRules.switchTab(tabCount: 1), .onlyOneTab)
        XCTAssertNil(TabRules.switchTab(tabCount: 2))
        XCTAssertNil(TabRules.adjacentTab(from: 0, count: 1, forward: true))
    }

    func testAdjacentTabWrapsAroundBothEnds() {
        XCTAssertEqual(TabRules.adjacentTab(from: 0, count: 3, forward: true), 1)
        XCTAssertEqual(TabRules.adjacentTab(from: 2, count: 3, forward: true), 0)
        XCTAssertEqual(TabRules.adjacentTab(from: 0, count: 3, forward: false), 2)
        XCTAssertEqual(TabRules.adjacentTab(from: 2, count: 3, forward: false), 1)
    }

    func testNumberedTabsSelectByPlaceAndNineTheLast() {
        XCTAssertEqual(TabRules.numberedTab(1, count: 3), 0)
        XCTAssertEqual(TabRules.numberedTab(3, count: 3), 2)
        XCTAssertNil(TabRules.numberedTab(4, count: 3))
        XCTAssertEqual(TabRules.numberedTab(9, count: 3), 2)
        XCTAssertEqual(TabRules.numberedTab(9, count: 12), 11)
        XCTAssertEqual(TabRules.numberedTab(8, count: 12), 7)
        XCTAssertNil(TabRules.numberedTab(9, count: 0))
    }

    @MainActor
    func testWindowRecognisesTheTabSwitchingKeys() {
        func key(_ modifiers: NSEvent.ModifierFlags, code: UInt16 = KeyCode.tab, characters: String = "\t") -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        }
        XCTAssertEqual(TabSwitchingWindow.tabSwitch(key([.command, .shift], code: 30, characters: "}")), true)
        XCTAssertEqual(TabSwitchingWindow.tabSwitch(key([.command, .shift], code: 33, characters: "{")), false)
        XCTAssertNil(TabSwitchingWindow.tabSwitch(key(.command, code: 30, characters: "]")))
        XCTAssertEqual(TabSwitchingWindow.tabSwitch(key(.control)), true)
        XCTAssertEqual(TabSwitchingWindow.tabSwitch(key([.control, .shift])), false)
        XCTAssertNil(TabSwitchingWindow.tabSwitch(key([])))
        XCTAssertNil(TabSwitchingWindow.tabSwitch(key(.shift)))
        XCTAssertNil(TabSwitchingWindow.tabSwitch(key([.control, .option])))
        XCTAssertNil(TabSwitchingWindow.tabSwitch(key(.control, code: KeyCode.space)))
    }
}

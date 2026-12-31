import AppKit
@testable import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// The diff header in windows and panels of every width.
@MainActor
final class DiffHeaderTests: XCTestCase {
    private func header(path: String, source: DiffSource = .unstaged, hunks: Int = 2, image: ImageDiffMode? = nil, offersEditing: Bool = false) -> DiffHeaderView {
        let changes = (0..<hunks).map { DiffHunk(oldStart: $0 * 20 + 1, oldCount: 1, newStart: $0 * 20 + 1, newCount: 1, section: "", lines: [], header: "@@", rawPatch: Data()) }
        let diff = FileDiff(path: path, oldPath: nil, isNew: false, isDeleted: false, isBinary: false, hunks: changes, rawHeader: Data())
        let header = DiffHeaderView()
        header.show(FileSelection(path: path, originalPath: nil, source: source), diff: diff, mode: .file, options: DiffOptions(), wrapsLines: false, isAlone: true, offersEditing: offersEditing)
        header.showImageModes(image, offered: ImageDiffMode.offered(includingText: true))
        return header
    }

    private func lay(_ header: DiffHeaderView, width: CGFloat) {
        header.frame = NSRect(x: 0, y: 0, width: width, height: Theme.Diff.headerHeight)
        header.layoutSubtreeIfNeeded()
    }

    private func frames(_ header: DiffHeaderView) -> [String: NSRect] {
        let views: [(String, NSView)] = [("title", header.title), ("modes", header.modes), ("toggles", header.toggles), ("steps", header.hunkSteps), ("images", header.imageModes), ("close", header.close)]
        return Dictionary(uniqueKeysWithValues: views.filter { $0.1.superview != nil && !$0.1.isHidden }.map { ($0.0, $0.1.convert($0.1.bounds, to: header)) })
    }

    /// At every width the name keeps its room, nothing overlaps, and Close keeps its size; the result depends on the width alone, not on the way there.
    func testHeaderFitsEveryWidth() throws {
        let long = "Sources/Garden/A very long name of a leaf that no header has room for, not even a wide one.svg"
        for path in ["leaf.svg", long] {
            for image in [nil, ImageDiffMode.sideBySide, .text] {
                for source in [DiffSource.unstaged, .staged] {
                    let header = self.header(path: path, source: source, image: image)
                    lay(header, width: 2000)
                    XCTAssertEqual(frames(header).keys.sorted(), (image == .sideBySide ? ["close", "images", "title"] : ["close", "modes", "steps", "title", "toggles"] + (image == nil ? [] : ["images"])).sorted())
                    let closeWidth = header.close.frame.width
                    XCTAssertFalse(header.modes.isCollapsed)
                    XCTAssertFalse(header.imageModes.isCollapsed)
                    var narrowing: [CGFloat: [String: NSRect]] = [:]
                    let widths = Array(stride(from: CGFloat(1400), through: Theme.Window.historyMinimum, by: -20))
                    for width in widths {
                        lay(header, width: width)
                        let frames = frames(header)
                        narrowing[width] = frames
                        let title = try XCTUnwrap(frames["title"])
                        XCTAssertGreaterThanOrEqual(title.width, min(header.title.nameWidth, Theme.Diff.minimumName), "\(path) \(width)")
                        XCTAssertEqual(header.close.frame.width, closeWidth, "\(width)")
                        XCTAssertLessThanOrEqual(try XCTUnwrap(frames["close"]).maxX, width, "\(width)")
                        let inOrder = frames.values.sorted { $0.minX < $1.minX }
                        for (left, right) in zip(inOrder, inOrder.dropFirst()) { XCTAssertLessThanOrEqual(left.maxX, right.minX + 1, "\(path) \(String(describing: image)) \(width)") }
                    }
                    for width in widths.reversed() {
                        lay(header, width: width)
                        XCTAssertEqual(frames(header), narrowing[width], "\(path) \(width)")
                    }
                }
            }
        }
    }

    /// The name of a hunk ends before its buttons at every width, however long it is.
    func testTheNameOfAHunkEndsBeforeItsButtons() throws {
        let section = "func prune(_ trees: [Tree], keeping branches: Set<Branch>, before season: Season) {"
        let header = DiffHunkView()
        let title = DiffHunkView.ButtonTitle(shown: "Stage Hunk", reserving: ["Stage Hunk", "Stage Lines"])
        header.show(DiffHunk(oldStart: 1, oldCount: 1, newStart: 1, newCount: 1, section: section, lines: [], header: "@@ -1 +1 @@ \(section)", rawPatch: Data()), action: title, discard: title)
        let label = try XCTUnwrap(header.subviews.compactMap { $0 as? NSTextField }.first)
        for width in stride(from: CGFloat(1400), through: Theme.Window.historyMinimum, by: -20) {
            header.frame = NSRect(x: 0, y: 0, width: width, height: Theme.Diff.headerHeight)
            header.layoutSubtreeIfNeeded()
            XCTAssertLessThan(label.frame.maxX, header.discard.frame.minX, "\(width)")
        }
    }

    /// E and the menu of the file start editing too, so the pencil never costs a control that has no other place in the header.
    func testThePencilGivesWayBeforeTheOtherControls() {
        let path = "Sources/Garden/Leaf.swift"
        let with = header(path: path, offersEditing: true)
        let without = header(path: path)
        lay(with, width: 2000)
        XCTAssertFalse(with.edit.isHidden)
        for width in stride(from: CGFloat(1400), through: Theme.Window.historyMinimum, by: -5) {
            lay(with, width: width)
            lay(without, width: width)
            XCTAssertEqual(frames(with).keys.sorted(), frames(without).keys.sorted(), "\(width)")
            if with.toggles.isHidden { XCTAssertTrue(with.edit.isHidden, "\(width)") }
        }
    }

    /// The drop-down shows the current mode and chooses like the segments do.
    func testCollapsedModesShowAndChangeTheMode() throws {
        let header = self.header(path: "leaf.svg", image: .text)
        lay(header, width: 520)
        XCTAssertTrue(header.imageModes.isCollapsed)
        XCTAssertTrue(header.modes.isCollapsed)
        XCTAssertEqual(header.imageModes.dropDown.titleOfSelectedItem, ImageDiffMode.text.title)
        XCTAssertEqual(header.modes.dropDown.titleOfSelectedItem, DiffMode.file.title)
        var chosen: [String] = []
        header.onImageModeChange = { chosen.append($0.title) }
        header.onModeChange = { chosen.append($0.title) }
        for (picker, index) in [(header.imageModes, 1), (header.modes, 0)] {
            picker.dropDown.menu?.performActionForItem(at: index)
            XCTAssertEqual(picker.segments.selectedSegment, index)
        }
        XCTAssertEqual(chosen, [ImageDiffMode.swipe.title, DiffMode.allCases[0].title])
    }

    /// A file whose changes are all left out has no lines, but keeps the toggle that brings them back.
    func testIgnoreWhitespaceStaysWhenItLeavesNothing() {
        let header = self.header(path: "leaf.txt", hunks: 0)
        XCTAssertTrue(header.toggles.isHidden)
        header.show(FileSelection(path: "leaf.txt", originalPath: nil, source: .unstaged), diff: FileDiff(path: "leaf.txt", oldPath: nil, isNew: false, isDeleted: false, isBinary: false, hunks: [], rawHeader: Data()), mode: .diff, options: DiffOptions(ignoresWhitespace: true), wrapsLines: false, isAlone: true)
        XCTAssertFalse(header.toggles.isHidden)
        XCTAssertTrue(header.toggles.isSelected(forSegment: 1))
    }
}

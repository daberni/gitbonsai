import AppKit
import XCTest
import GitEngine
@testable import GitBonsai
@testable import GitBonsaiCore

/// The detail panel's file list creates views only for the rows on screen, so a huge commit opens as fast as a small one; the `files.10k.firstRows` benchmark measures how fast.
@MainActor
final class FileListViewTests: XCTestCase {
    func testTenThousandFilesCreateViewsOnlyForVisibleRows() {
        let fileCount = 10_000
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 360, height: 800))
        let document = FlippedView(frame: scroll.bounds)
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        let list = FileListView()
        document.addSubview(list)
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalToConstant: 360),
            list.topAnchor.constraint(equalTo: document.topAnchor),
            list.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scroll
        let rows = (0..<fileCount).map { index in
            FileRowView.Model(selection: FileSelection(path: "Sources/File\(index).swift", originalPath: nil, source: .unstaged), letter: "M", color: Theme.ochre, stat: DiffStat(added: 1, removed: 0), note: nil)
        }
        list.show([FileListView.Section(title: "Files", rows: rows)])
        scroll.layoutSubtreeIfNeeded()
        scroll.displayIfNeeded()
        XCTAssertEqual(list.models.count, fileCount)
        XCTAssertGreaterThan(rowViews(in: list), 0)
        XCTAssertLessThan(rowViews(in: list), 100, "only the visible rows have views")
    }

    /// Space or ⌘⌫ moves the selected files out of their section; the file then in the first one's place follows, or the one above at the end, never one of another section.
    func testFileFollowingSelectionStaysInItsSection() {
        let list = FileListView()
        let a = file("a", .unstaged), b = file("b", .unstaged), c = file("c", .unstaged), d = file("d", .unstaged), s = file("s", .staged)
        list.show(sections(unstaged: [a, b, c, d], staged: [s]))
        list.selection = [b]
        XCTAssertEqual(list.fileFollowingSelection(), c)
        list.selection = [b, c]
        XCTAssertEqual(list.fileFollowingSelection(), d)
        list.selection = [a, c]
        XCTAssertEqual(list.fileFollowingSelection(), b, "the gap between selected files is next")
        list.selection = [c, d]
        XCTAssertEqual(list.fileFollowingSelection(), b, "at the end, the file above")
        list.selection = [a, b, c, d]
        XCTAssertNil(list.fileFollowingSelection(), "an emptied section selects nothing")
        list.selection = [s]
        XCTAssertNil(list.fileFollowingSelection())
    }

    /// A file that left its section hands the selection to its neighbour in the rows shown before, in one step; files still there stay selected.
    func testReplacedRowsKeepTheSelectionsPlace() {
        let list = FileListView()
        let a = file("a", .unstaged), b = file("b", .unstaged), c = file("c", .unstaged)
        var chosen: [[FileSelection]] = []
        list.onSelect = { chosen.append($0) }
        list.show(sections(unstaged: [a, b, c], staged: []))
        list.selection = [b]
        list.show(sections(unstaged: [a, c], staged: [file("b", .staged)]), keepingPlace: true)
        XCTAssertEqual(chosen, [[c]])
        XCTAssertEqual(list.selection, [c])
        list.show(sections(unstaged: [a], staged: [file("b", .staged), file("c", .staged)]), keepingPlace: true)
        XCTAssertEqual(chosen.last, [a], "the last file hands over to the one above")
        list.selection = [a, file("b", .staged)]
        list.show(sections(unstaged: [], staged: [file("a", .staged), file("b", .staged), file("c", .staged)]), keepingPlace: true)
        XCTAssertEqual(list.selection, [file("b", .staged)], "files still listed stay selected")
        list.show(sections(unstaged: [], staged: [file("a", .staged), file("b", .staged), file("c", .staged)]), keepingPlace: true)
        XCTAssertEqual(chosen.count, 3, "an unchanged selection is no change")
    }

    private func file(_ name: String, _ source: DiffSource) -> FileSelection {
        FileSelection(path: name, originalPath: nil, source: source)
    }

    private func sections(unstaged: [FileSelection], staged: [FileSelection]) -> [FileListView.Section] {
        let row = { (file: FileSelection) in FileRowView.Model(selection: file, letter: "M", color: Theme.ochre, stat: nil, note: nil) }
        return [FileListView.Section(title: "Unstaged", rows: unstaged.map(row)), FileListView.Section(title: "Staged", rows: staged.map(row))]
    }

    private func rowViews(in view: NSView) -> Int {
        view.subviews.reduce(view is FileRowView ? 1 : 0) { $0 + rowViews(in: $1) }
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

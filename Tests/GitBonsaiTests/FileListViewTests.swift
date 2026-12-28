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

    /// The line counts sit at a row's right end, so every row ends where the list ends while the detail panel is dragged narrower and wider; a cell left at an earlier width cuts them off.
    func testRowsFollowTheListsWidth() throws {
        for layout in AppSettings.FileListLayout.allCases {
            let list = FileListView()
            list.fileLayout = layout
            let width = list.widthAnchor.constraint(equalToConstant: 400)
            width.isActive = true
            let container = FlippedView(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
            container.addSubview(list)
            NSLayoutConstraint.activate([list.topAnchor.constraint(equalTo: container.topAnchor), list.leadingAnchor.constraint(equalTo: container.leadingAnchor)])
            list.show(sections(unstaged: [file("Sources/App/a", .unstaged), file("b", .unstaged)], staged: [file("c", .staged)]))
            let table = try XCTUnwrap(list.subviews.first { $0 is FileTable } as? FileTable)
            for step in [400, 390, 340, 280, 300, 900, 280] as [CGFloat] {
                width.constant = step
                container.layoutSubtreeIfNeeded()
                var rows = 0
                table.enumerateAvailableRowViews { rowView, row in
                    rows += 1
                    XCTAssertEqual((rowView.view(atColumn: 0) as? NSView)?.frame.maxX, step, "\(layout), row \(row)")
                }
                XCTAssertEqual(rows, table.numberOfRows)
            }
        }
    }

    /// The list is as tall as its rows, also after a folder closed, so the detail panel scrolls exactly to the last one.
    func testHeightFollowsTheRows() throws {
        let list = FileListView()
        list.fileLayout = .tree
        list.show(sections(unstaged: [file("Sources/a", .unstaged), file("Sources/b", .unstaged)], staged: [file("c", .staged)]))
        let table = try XCTUnwrap(list.subviews.first { $0 is FileTable } as? FileTable)
        let headers = 2 * Theme.FileList.sectionHeight + Theme.FileList.sectionGap
        XCTAssertEqual(list.fittingSize.height, headers + 4 * Theme.FileList.rowHeight)
        let folder = try XCTUnwrap(list.row(ofFolder: "Sources", inSection: 0))
        table.collapseItem(table.item(atRow: folder))
        XCTAssertEqual(list.fittingSize.height, headers + 2 * Theme.FileList.rowHeight)
        list.show([])
        XCTAssertEqual(list.fittingSize.height, 0)
    }

    /// A click on a disclosure triangle animates, and the outline then keeps its new height to itself; the list still takes it on, for a folder in a folder too.
    func testHeightFollowsTheDisclosureTriangles() throws {
        let list = FileListView()
        list.fileLayout = .tree
        list.show(sections(unstaged: ["Sources/App/a", "Sources/App/b", "Sources/Core/c", "Tests/d"].map { file($0, .unstaged) }, staged: []))
        let container = FlippedView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        container.addSubview(list)
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: container.topAnchor),
            list.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            list.widthAnchor.constraint(equalToConstant: 300),
        ])
        let window = NSWindow(contentRect: container.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        window.layoutIfNeeded()
        let table = try XCTUnwrap(list.subviews.first { $0 is FileTable } as? FileTable)
        let headers = 2 * Theme.FileList.sectionHeight + Theme.FileList.sectionGap
        // Closes the inner folder, then the one around it, and opens both again.
        for (folder, rows) in [("App", 6), ("Sources", 3), ("Sources", 6), ("App", 8)] {
            let row = try XCTUnwrap(list.row(ofFolder: folder, inSection: 0))
            let triangle = try XCTUnwrap(table.rowView(atRow: row, makeIfNecessary: true)?.subviews.first { $0 is NSButton } as? NSButton)
            triangle.performClick(nil)
            window.layoutIfNeeded()
            XCTAssertEqual(list.frame.height, headers + CGFloat(rows) * Theme.FileList.rowHeight, "\(folder), \(rows) rows")
        }
    }

    /// Space or ⌘⌫ moves the selected files out of their section; the file then in the first one's place follows, or the one above at the end, never one of another section.
    func testFileFollowingSelectionStaysInItsSection() {
        let a = file("a", .unstaged), b = file("b", .unstaged), c = file("c", .unstaged), d = file("d", .unstaged), s = file("s", .staged)
        /// The selection once the `selected` files left the list.
        func selection(afterLeaving selected: [FileSelection]) -> [FileSelection] {
            let list = FileListView()
            list.show(sections(unstaged: [a, b, c, d], staged: [s]))
            list.selection = selected
            list.show(sections(unstaged: [a, b, c, d].filter { !selected.contains($0) }, staged: [s].filter { !selected.contains($0) }), keepingPlace: true)
            return list.selection
        }
        XCTAssertEqual(selection(afterLeaving: [b]), [c])
        XCTAssertEqual(selection(afterLeaving: [b, c]), [d])
        XCTAssertEqual(selection(afterLeaving: [a, c]), [b], "the gap between selected files is next")
        XCTAssertEqual(selection(afterLeaving: [c, d]), [b], "at the end, the file above")
        XCTAssertEqual(selection(afterLeaving: [a, b, c, d]), [], "an emptied section selects nothing")
        XCTAssertEqual(selection(afterLeaving: [s]), [])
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

    /// A chosen folder shows as selected instead of its files, also for the rows that scroll into view later.
    func testFilesOfASelectedFolderStayPlainWhenScrolledIntoView() throws {
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 360, height: 300))
        let document = FlippedView(frame: scroll.bounds)
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        let list = FileListView()
        list.fileLayout = .tree
        document.addSubview(list)
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalToConstant: 360),
            list.topAnchor.constraint(equalTo: document.topAnchor),
            list.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        list.show(sections(unstaged: (100..<300).map { file("Sources/File\($0).swift", .unstaged) }, staged: []))
        scroll.layoutSubtreeIfNeeded()
        let folder = try XCTUnwrap(list.row(ofFolder: "Sources", inSection: 0))
        list.click(atTableRow: folder, flags: [])
        XCTAssertEqual(list.selection.count, 200)

        document.scroll(CGPoint(x: 0, y: 3000))
        scroll.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(list.subviews.first { $0 is FileTable } as? FileTable)
        let cells = table.rows(in: table.visibleRect).lowerBound..<table.rows(in: table.visibleRect).upperBound
        XCTAssertGreaterThan(cells.lowerBound, 50)
        for row in cells {
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? FileListRow)
            XCTAssertFalse(cell.isSelected, "row \(row)")
        }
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

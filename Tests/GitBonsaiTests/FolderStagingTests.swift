import GitBonsaiTestSupport
import AppKit
import XCTest
import GitEngine
@testable import GitBonsai
import GitBonsaiCore

/// In the folder tree a folder row stands for every file in it: Space, its buttons and its menu stage, unstage or discard them all, whatever state each file is in.
@MainActor
final class FolderStagingTests: XCTestCase {
    private var repo: FixtureRepo!
    private var tab: TabFixture!
    private var window: NSWindow!

    override func setUp() async throws {
        repo = try FixtureRepo(name: "folder-staging")
        try repo.write("src/app/main.swift", "one\n")
        try repo.write("src/app/view.swift", "one\n")
        try repo.write("src/app/both.swift", "one\ntwo\nthree\nfour\nfive\nsix\nseven\n")
        try repo.write("old/moved.txt", "moved\n")
        try repo.write("README.md", "readme\n")
        _ = try repo.git("add", ".")
        _ = try repo.git("commit", "-q", "-m", "initial")
        // Unstaged, staged and partially staged files in one folder, an untracked file with a unicode path in another, a staged rename into the folder.
        try repo.write("src/app/main.swift", "changed\n")
        try repo.write("src/app/view.swift", "changed\n")
        _ = try repo.git("add", "src/app/view.swift")
        try repo.write("src/app/both.swift", "staged\ntwo\nthree\nfour\nfive\nsix\nseven\n")
        _ = try repo.git("add", "src/app/both.swift")
        try repo.write("src/app/both.swift", "staged\ntwo\nthree\nfour\nfive\nsix\nunstaged\n")
        try repo.write("src/lib/ünïcode 名前.txt", "new\n")
        _ = try repo.git("mv", "old/moved.txt", "src/app/moved.txt")
        try repo.write("README.md", "changed\n")
        tab = TabFixture(repo) { $0.set("tree", forKey: "fileListLayout") }
        try await tab.load()
        window = Snapshot.window(for: tab.controller.view, size: CGSize(width: 1000, height: 600), appearance: .aqua)
        tab.controller.history.select(row: 0, scroll: true)
        try await waitUntil { self.list?.models.count == 7 }
    }

    override func tearDown() async throws {
        window.close()
        tab.context.lifecycle.close()
        repo.remove()
    }

    /// ↓ reaches the top folder first; Space stages the folder's unstaged, partially staged and untracked files and nothing outside it.
    func testSpaceOnAFolderStagesEveryFileInIt() async throws {
        window.makeFirstResponder(fileTable)
        list?.moveSelection(by: 1)
        XCTAssertEqual(Set(list?.selection.map(\.path) ?? []), ["src/app/main.swift", "src/app/both.swift", "src/lib/ünïcode 名前.txt"], "the folder selects its files")
        fileTable?.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)))
        try await waitUntil { (try? self.repo.git("diff", "--name-only")) == "README.md" && (try? self.repo.git("ls-files", "--others", "--exclude-standard")) == "" }
        XCTAssertEqual(try porcelain(), ["M  src/app/both.swift", "M  src/app/main.swift", "M  src/app/view.swift", "R  old/moved.txt -> src/app/moved.txt", "A  \"src/lib/ünïcode 名前.txt\"", " M README.md"].sorted(), "porcelain quotes a path with a space")
    }

    /// A scroller that hides by itself takes no room, so it must not lie over the layout switch or the rows and their buttons.
    func testScrollerLeavesTheListAlone() async throws {
        let toggle = try SheetUI.control(LinkButton.self, identifiedBy: "files.layoutToggle", in: window)
        let table = try XCTUnwrap(fileTable)
        let scroll = try XCTUnwrap(toggle.enclosingScrollView)
        let scroller = try XCTUnwrap(scroll.verticalScroller)
        for style in [NSScroller.Style.overlay, .legacy] {
            scroll.scrollerStyle = style
            window.layoutIfNeeded()
            let start = scroller.convert(scroller.bounds, to: nil).minX
            // The scroller is a point wider than the panel's padding, and its knob starts further in.
            for view in [toggle, table] { XCTAssertLessThanOrEqual(view.convert(view.bounds, to: nil).maxX, start + 1, "\(type(of: view)) with scroller style \(style.rawValue)") }
        }
    }

    /// A folder and files are never selected together: the folder row alone shows its files' selection, and a click on a file inside selects only that file.
    func testFolderAndFilesAreNeverSelectedTogether() async throws {
        let table = try XCTUnwrap(fileTable)
        let folder = try XCTUnwrap(list?.row(ofFolder: "src", inSection: 0))
        list?.click(atTableRow: folder, flags: [])
        XCTAssertEqual(table.selectedRowIndexes, [folder])
        XCTAssertEqual(list?.selection.count, 3)
        list?.click(atTableRow: folder + 3, flags: [])
        XCTAssertEqual(table.selectedRowIndexes, [folder + 3])
        XCTAssertEqual(list?.selection.count, 1)
        list?.click(atTableRow: folder, flags: .command)
        XCTAssertEqual(table.selectedRowIndexes, [folder], "⌘ swaps the files for the folder instead of adding it")
        list?.click(atTableRow: folder + 3, flags: .command)
        XCTAssertEqual(table.selectedRowIndexes, [folder + 3], "and a file for the folder")
    }

    /// The staged side joins single folders into "src/app"; unstaging it takes the rename out of the index as a whole, its original path in another folder included, and keeps the unstaged half of the partially staged file.
    func testUnstageButtonOnAFolderUnstagesRenamesAsAWhole() async throws {
        let row = try XCTUnwrap(list?.row(ofFolder: "src/app", inSection: 1))
        list?.perform(.unstage, atTableRow: row)
        try await waitUntil { (try? self.repo.git("diff", "--cached", "--name-only")) == "" }
        let status = try porcelain()
        XCTAssertTrue(status.contains(" D old/moved.txt"), "\(status)")
        XCTAssertTrue(status.contains("?? src/app/moved.txt"), "\(status)")
        XCTAssertEqual(try String(contentsOf: repo.url.appendingPathComponent("src/app/both.swift"), encoding: .utf8), "staged\ntwo\nthree\nfour\nfive\nsix\nunstaged\n", "the working tree keeps both changes")
    }

    /// Discarding a folder asks first, then restores its tracked files to the index and moves its untracked files to the Trash; staged changes stay.
    func testDiscardOnAFolderKeepsStagedChanges() async throws {
        tab.prompter.replies = [.confirm]
        let row = try XCTUnwrap(list?.row(ofFolder: "src", inSection: 0))
        list?.perform(.discard, atTableRow: row)
        let untracked = repo.url.appendingPathComponent("src/lib/ünïcode 名前.txt").path
        try await waitUntil { (try? self.repo.git("diff", "--name-only")) == "README.md" && !FileManager.default.fileExists(atPath: untracked) }
        XCTAssertEqual(tab.prompter.asked.count, 1)
        XCTAssertEqual(repo.trashed.map(\.precomposedStringWithCanonicalMapping), ["ünïcode 名前.txt".precomposedStringWithCanonicalMapping])
        XCTAssertEqual(try String(contentsOf: repo.url.appendingPathComponent("src/app/both.swift"), encoding: .utf8), "staged\ntwo\nthree\nfour\nfive\nsix\nseven\n")
        XCTAssertEqual(try repo.git("diff", "--cached", "--name-only").split(separator: "\n").map(String.init).sorted(), ["src/app/both.swift", "src/app/moved.txt", "src/app/view.swift"])
    }

    /// ← closes the folder at the cursor and → opens it again; the files stay selected while hidden.
    func testArrowsCollapseAndExpandFolders() async throws {
        window.makeFirstResponder(fileTable)
        list?.moveSelection(by: 1)
        let selected = list?.selection
        XCTAssertNotNil(list?.row(ofFolder: "app", inSection: 0))
        XCTAssertTrue(list?.expandOrCollapse(false) == true)
        XCTAssertNil(list?.row(ofFolder: "app", inSection: 0), "hidden in the collapsed folder")
        XCTAssertEqual(list?.selection, selected)
        XCTAssertTrue(list?.expandOrCollapse(true) == true)
        XCTAssertNotNil(list?.row(ofFolder: "app", inSection: 0))
        XCTAssertTrue(list?.expandOrCollapse(true) == true, "→ on an open folder steps into it")
        XCTAssertEqual(list?.selection.map(\.path).sorted(), ["src/app/both.swift", "src/app/main.swift"])
        XCTAssertTrue(list?.expandOrCollapse(false) == true)
        XCTAssertTrue(list?.expandOrCollapse(false) == true, "← on a closed folder steps out to its parent")
        XCTAssertEqual(list?.selection, selected)
    }

    /// The switch above the list changes the one setting, and every list follows it.
    func testSwitchAboveTheListChangesTheLayout() async throws {
        let summary = try SheetUI.first(FileListSummary.self, in: tab.controller.detail)
        let button = try XCTUnwrap(summary.subviews.first { $0 is NSButton } as? NSButton)
        button.performClick(nil)
        XCTAssertEqual(tab.context.settings.fileListLayout, .flat)
        XCTAssertEqual(list?.fileLayout, .flat)
        XCTAssertEqual(summary.layout, .flat)
    }

    private func porcelain() throws -> [String] {
        try repo.git("-c", "core.quotepath=off", "status", "--porcelain").split(separator: "\n").map(String.init).sorted()
    }

    private var list: FileListView? { tab.controller.detail.files.list }
    private var fileTable: FileTable? { list?.subviews.first { $0 is FileTable } as? FileTable }
}

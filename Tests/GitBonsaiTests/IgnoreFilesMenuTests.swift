import AppKit
import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
import GitBonsaiCore

/// "Ignore" in the menu of the working directory's file list, from the row to git's answer.
@MainActor
final class IgnoreFilesMenuTests: XCTestCase {
    private var repo: FixtureRepo!
    private var tab: TabFixture!
    private var window: NSWindow!

    override func setUp() async throws {
        repo = try FixtureRepo(name: "ignore-menu")
        try repo.commit("base", file: "src/main.swift", contents: "one\n")
        try repo.write("src/main.swift", "two\n")
        for path in ["build/out/a.log", "build/out/b.log", "build/c.log", "build/.env", "notes.txt", "src/new.swift"] { try repo.write(path, "x\n") }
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

    private var list: FileListView? { tab.controller.detail.files.list }

    private func ignoreEntry(_ paths: [String]) -> MenuEntry? {
        let targets = list?.models.filter { paths.contains($0.selection.path) }.map(\.target) ?? []
        XCTAssertEqual(targets.count, paths.count)
        return tab.fileMenus.fileMenu(for: targets).entry("Ignore")
    }

    private func choices(_ paths: [String]) -> [String]? {
        ignoreEntry(paths)?.submenu?.joined().map(\.plainTitle)
    }

    func testChoicesFitEveryFile() {
        XCTAssertEqual(choices(["build/c.log"]), ["c.log", "All *.log files", "Folder build/"])
        XCTAssertEqual(choices(["notes.txt"]), ["notes.txt", "All *.txt files"], "the root is no folder to ignore")
        XCTAssertEqual(choices(["build/.env"]), [".env", "Folder build/"], "a dotfile has no extension")
        XCTAssertEqual(choices(["build/out/a.log", "build/out/b.log"]), ["2 files", "All *.log files", "Folder build/out/"])
        XCTAssertEqual(choices(["build/out/a.log", "build/c.log"]), ["2 files", "All *.log files", "Folder build/"], "the deepest folder around both")
        XCTAssertEqual(choices(["build/c.log", "notes.txt"]), ["2 files"])
    }

    /// "build/out" is common text of both paths, but no folder around both.
    func testTheSharedFolderEndsAtASlash() {
        let targets = ["build/out/a.log", "build/output/b.txt"].map { FileTarget(selection: FileSelection(path: $0, originalPath: nil, source: .untracked), state: nil) }
        XCTAssertEqual(tab.fileMenus.fileMenu(for: targets).entry("Ignore")?.submenu?.joined().map(\.plainTitle), ["2 files", "Folder build/"])
    }

    func testTrackedFilesHaveNoIgnoreAndDisableItForAMixedSelection() {
        XCTAssertNil(ignoreEntry(["src/main.swift"]))
        XCTAssertEqual(ignoreEntry(["src/main.swift", "src/new.swift"])?.disabledReason, "Git already tracks some of the selected files; ignore rules have no effect on them")
    }

    /// The list and git agree after a rule for several files; the new `.gitignore` shows up in the list.
    func testIgnoringSeveralFilesRefreshesTheList() async throws {
        try XCTUnwrap(ignoreEntry(["build/out/a.log", "notes.txt"])?.submenu?.first?.first).run()
        try await waitUntil { self.list?.models.count == 6 }
        XCTAssertEqual(Set(list?.models.map(\.selection.path) ?? []), [".gitignore", "build/.env", "build/c.log", "build/out/b.log", "src/main.swift", "src/new.swift"])
        XCTAssertEqual(try repo.git("check-ignore", "build/out/a.log", "notes.txt"), "build/out/a.log\nnotes.txt")
        XCTAssertEqual(tab.prompter.asked, [])
    }

    /// The deepest folder around the files of a folder row is the row's own.
    func testAFolderRowOffersItsFolder() async throws {
        let row = try XCTUnwrap(list?.tableRow(ofFolder: "build/", inSection: "unstaged"))
        let menu = try XCTUnwrap(list?.menu(atTableRow: row))
        let ignore = try XCTUnwrap(menu.items.first { $0.title == "Ignore" }?.submenu)
        XCTAssertEqual(ignore.items.count, 2, "the files share no extension")
        XCTAssertTrue(ignore.items[1].title.hasPrefix("Folder build/"), ignore.items[1].title)
        ignore.performActionForItem(at: 1)
        try await waitUntil { self.list?.models.count == 4 }
        XCTAssertEqual(try repo.git("ls-files", "--others", "--exclude-standard"), ".gitignore\nnotes.txt\nsrc/new.swift")
    }

    func testAFailedWriteIsReported() async throws {
        try FileManager.default.createDirectory(at: repo.url.appendingPathComponent(".gitignore"), withIntermediateDirectories: true)
        try XCTUnwrap(ignoreEntry(["notes.txt"])?.submenu?.first?.first).run()
        try await waitUntil { !self.tab.prompter.reports.isEmpty }
        XCTAssertTrue(tab.prompter.reports[0].hasPrefix("Couldn’t Ignore Files"), tab.prompter.reports[0])
    }
}

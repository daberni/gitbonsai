import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Stacked diffs of working directory files after the index changed.
@MainActor
final class StackedDiffTests: XCTestCase {
    /// Files that left the unstaged side together leave the stack in one step.
    func testFilesStagedTogetherLeaveTheStackAtOnce() async throws {
        let fixture = try RepositoryFixture()
        let tab = TabFixture(fixture.repo)
        defer { tab.context.lifecycle.close(); fixture.remove() }
        let repo = fixture.repo
        let names = ["one.txt", "two.txt", "three.txt"]
        for name in names { try repo.write(name, "old\n") }
        try repo.git("add", "-A")
        try repo.commit("base", file: "base.txt", contents: "base\n")
        for name in names { try repo.write(name, "new\n") }
        try await tab.load()

        let stack = tab.controller.stackedDiff
        let files = names.map { FileSelection(path: $0, originalPath: nil, source: .unstaged) }
        stack.show(files)
        try await waitUntil { stack.parts.count == 3 && stack.parts.allSatisfy { $0.selection != nil } }

        try repo.git("add", "one.txt", "two.txt")
        stack.reload()
        try await waitUntil { stack.files.count == 1 }

        XCTAssertEqual(stack.parts.map(\.selection), [files[2]])
    }

    /// A reload that arrives while the stack still reads its files, such as from the file watcher, reads them again instead of dropping the stack.
    func testReloadWhileReadingStillShowsTheStack() async throws {
        let fixture = try RepositoryFixture()
        let tab = TabFixture(fixture.repo)
        defer { tab.context.lifecycle.close(); fixture.remove() }
        let repo = fixture.repo
        let names = ["one.txt", "two.txt"]
        for name in names { try repo.write(name, "old\n") }
        try repo.git("add", "-A")
        try repo.commit("base", file: "base.txt", contents: "base\n")
        for name in names { try repo.write(name, "new\n") }
        try await tab.load()

        let stack = tab.controller.stackedDiff
        let files = names.map { FileSelection(path: $0, originalPath: nil, source: .unstaged) }
        var ready = false
        stack.show(files) { ready = true }
        stack.reload()
        try await waitUntil { ready }

        XCTAssertEqual(stack.parts.map(\.selection), files)
    }

    /// Two changed SVGs and a changed text file, of which the first `count` are selected.
    private func openStack(_ tab: TabFixture, in repo: FixtureRepo, selecting count: Int) async throws -> [FileSelection] {
        let names = ["one.svg", "two.svg", "words.txt"]
        for name in names.prefix(2) { try repo.write(name, Self.svg("green")) }
        try repo.write("words.txt", "old\n")
        try repo.git("add", "-A")
        try repo.commit("base", file: "base.txt", contents: "base\n")
        for name in names.prefix(2) { try repo.write(name, Self.svg("olive")) }
        try repo.write("words.txt", "new\n")
        try await tab.load()
        let files = names.map { FileSelection(path: $0, originalPath: nil, source: .unstaged) }
        try await select(Array(files.prefix(count)), in: tab)
        return files
    }

    private func select(_ files: [FileSelection], in tab: TabFixture) async throws {
        tab.controller.openFiles(files)
        try await settle(tab)
    }

    private func settle(_ tab: TabFixture) async throws {
        try await waitUntil { !tab.controller.diff.model.isReading && !tab.controller.stackedDiff.model.isReading }
    }

    /// Every control in a file's header means that file: the other files of the stack stay as they are.
    func testControlsOfAHeaderChangeOnlyItsFile() async throws {
        let fixture = try RepositoryFixture()
        let tab = TabFixture(fixture.repo)
        defer { tab.context.lifecycle.close(); fixture.remove() }
        _ = try await openStack(tab, in: fixture.repo, selecting: 3)
        let parts = tab.controller.stackedDiff.parts

        parts[0].switchImageMode(to: .swipe)
        parts[2].switchMode(to: .file)
        try await settle(tab)
        parts[2].changeOptions(to: DiffOptions(showsInvisibles: true))
        parts[1].changeOptions(to: DiffOptions(ignoresWhitespace: true))
        try await settle(tab)

        XCTAssertEqual(parts.prefix(2).map(\.imageMode), [.swipe, .sideBySide])
        XCTAssertEqual(parts.map(\.mode), [.diff, .diff, .file])
        XCTAssertEqual(parts.map(\.style.options), [DiffOptions(), DiffOptions(ignoresWhitespace: true), DiffOptions(showsInvisibles: true)])
        XCTAssertFalse(parts[2].fileViewer.isHidden)
    }

    /// A file keeps its choices while it stays selected, alone or with others; out of the selection it forgets them and starts with the last choice made anywhere.
    func testChoicesLastAsLongAsTheFileIsSelected() async throws {
        let fixture = try RepositoryFixture()
        let tab = TabFixture(fixture.repo)
        defer { tab.context.lifecycle.close(); fixture.remove() }
        let files = try await openStack(tab, in: fixture.repo, selecting: 1)
        let (diff, stack) = (tab.controller.diff, tab.controller.stackedDiff)
        diff.switchImageMode(to: .swipe)

        try await select(Array(files.prefix(2)), in: tab)
        XCTAssertEqual(stack.parts.map(\.imageMode), [.swipe, .swipe], "the new file starts with the last choice")
        stack.parts[1].switchImageMode(to: .onionSkin)

        try fixture.repo.git("add", "words.txt")
        stack.reload()
        try await settle(tab)
        try await select(files.prefix(2) + [FileSelection(path: "words.txt", originalPath: nil, source: .staged)], in: tab)
        XCTAssertEqual(stack.parts.prefix(2).map(\.imageMode), [.swipe, .onionSkin])

        try await select([files[0]], in: tab)
        XCTAssertEqual(diff.imageMode, .swipe)

        try await select([files[1]], in: tab)
        diff.switchImageMode(to: .text)
        try await select([files[0]], in: tab)
        XCTAssertEqual(diff.imageMode, .text, "it left the selection")
        diff.switchImageMode(to: .swipe)
        tab.controller.showGraph()
        tab.context.app.persistence.defaults.set(ImageDiffMode.onionSkin.rawValue, forKey: "imageDiffMode")
        try await select([files[0]], in: tab)
        XCTAssertEqual(diff.imageMode, .onionSkin, "the graph selects no file")
    }

    /// Too many files to stack show only their count, but stay selected.
    func testChoicesOutlastASelectionTooLargeToStack() async throws {
        let fixture = try RepositoryFixture()
        let tab = TabFixture(fixture.repo)
        defer { tab.context.lifecycle.close(); fixture.remove() }
        let files = try await openStack(tab, in: fixture.repo, selecting: 2)
        let stack = tab.controller.stackedDiff
        stack.parts[0].switchImageMode(to: .swipe)
        stack.parts[1].switchImageMode(to: .onionSkin)

        let more = (0...Theme.Diff.maximumStacked).map { FileSelection(path: "more\($0).txt", originalPath: nil, source: .untracked) }
        try await select(files.prefix(2) + more, in: tab)
        XCTAssertTrue(stack.parts.isEmpty)
        try await select(Array(files.prefix(2)), in: tab)

        XCTAssertEqual(stack.parts.map(\.imageMode), [.swipe, .onionSkin])
    }

    /// "Whole file" is the mode of the lines: a changed SVG shows its image alone, and its whole text once the image mode is the text.
    func testChangedSVGInWholeFileModeShowsEitherItsImageOrItsText() async throws {
        let fixture = try RepositoryFixture()
        let tab = TabFixture(fixture.repo) { DiffPreferences(defaults: $0).mode = .file }
        defer { tab.context.lifecycle.close(); fixture.remove() }
        let repo = fixture.repo
        try repo.commit("base", file: "leaf.svg", contents: Self.svg("green"))
        try repo.write("leaf.svg", Self.svg("olive"))
        try await tab.load()

        let diff = tab.controller.diff
        diff.show(FileSelection(path: "leaf.svg", originalPath: nil, source: .unstaged))
        try await waitUntil { diff.selection != nil }
        func hidden() -> [Bool] { [diff.imageView, diff.fileViewer, diff.fileOverview, diff.scroll].map(\.isHidden) }
        XCTAssertEqual(hidden(), [false, true, true, true])
        diff.switchImageMode(to: .text)
        XCTAssertEqual(hidden(), [true, false, false, true])
        XCTAssertTrue(diff.fileViewer.textView.string.contains("olive"))
        diff.switchImageMode(to: .swipe)
        XCTAssertEqual(hidden(), [false, true, true, true])
    }

    private static func svg(_ fill: String) -> String { "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"64\" height=\"64\">\n  <circle cx=\"32\" cy=\"32\" r=\"24\" fill=\"\(fill)\"/>\n</svg>\n" }
}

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

        let stack = tab.controller.diff
        let files = names.map { FileSelection(path: $0, originalPath: nil, source: .unstaged) }
        stack.show(files)
        try await waitUntil { stack.files.count == 3 }

        try repo.git("add", "one.txt", "two.txt")
        stack.reload()
        try await waitUntil { stack.files.count == 1 }

        XCTAssertEqual(stack.files.map(\.selection), [files[2]])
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

        let stack = tab.controller.diff
        let files = names.map { FileSelection(path: $0, originalPath: nil, source: .unstaged) }
        var ready = false
        stack.show(files) { ready = true }
        stack.reload()
        try await waitUntil { ready }

        XCTAssertEqual(stack.files.map(\.selection), files)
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
        try await waitUntil { !tab.controller.diff.model.isReading }
    }

    /// The controls in a file's header mean that file, those in the bar every file.
    func testHeadersChangeTheirFileAndTheBarChangesAll() async throws {
        let fixture = try RepositoryFixture()
        let tab = TabFixture(fixture.repo)
        defer { tab.context.lifecycle.close(); fixture.remove() }
        _ = try await openStack(tab, in: fixture.repo, selecting: 3)
        let parts = tab.controller.diff.files

        let diff = tab.controller.diff
        diff.switchImageMode(to: .swipe, of: parts[0])
        diff.switchMode(to: .file, of: parts[2])
        try await settle(tab)
        for segment in 0...1 {
            diff.bar.toggles.selectedSegment = segment
            diff.bar.toggles.setSelected(true, forSegment: segment)
            diff.bar.toggles.sendAction(diff.bar.toggles.action, to: diff.bar.toggles.target)
        }
        try await settle(tab)

        XCTAssertEqual(parts.prefix(2).map(\.imageMode), [.swipe, .sideBySide])
        XCTAssertEqual(parts.map(\.mode), [.diff, .diff, .file])
        XCTAssertEqual(parts.map(\.style.options), Array(repeating: DiffOptions(showsInvisibles: true, ignoresWhitespace: true), count: 3))
        guard case .wholeFile = parts[2].content else { return XCTFail("the third file shows whole") }
        XCTAssertEqual(tab.context.settings.diffOptions, DiffOptions(showsInvisibles: true, ignoresWhitespace: true))

        // Another tab turns both off again.
        tab.context.settings.diffOptions = DiffOptions()
        try await settle(tab)
        XCTAssertEqual(parts.map(\.style.options), Array(repeating: DiffOptions(), count: 3))
        XCTAssertFalse(diff.bar.toggles.isSelected(forSegment: 0) || diff.bar.toggles.isSelected(forSegment: 1))
    }

    /// A narrow bar gives up the toggles first, then the steps, and never its title, actions or Close, also when it already is narrow as it appears.
    func testTheBarKeepsItsActionsInANarrowWindow() {
        for (width, shown) in [(700, [true, true]), (464, [false, true]), (400, [false, false])] as [(CGFloat, [Bool])] {
            let bar = StackedDiffBar()
            bar.trailingInset = 15
            let window = Snapshot.window(for: bar, size: CGSize(width: width, height: Theme.Diff.headerHeight), appearance: .aqua)
            defer { window.close() }
            for _ in 0..<2 {
                bar.show(count: 2, actions: [.discard, .stage], showsDiffs: true, stepsHunks: true)
                window.layoutIfNeeded()
                let isWhole = { (view: NSView) in view.window != nil && !view.isHiddenOrHasHiddenAncestor && bar.bounds.contains(view.convert(view.bounds, to: bar)) }
                XCTAssertTrue(isWhole(bar.close), "at \(width)")
                XCTAssertEqual([bar.toggles, bar.hunkSteps].map(isWhole), shown, "at \(width)")
            }
        }
    }

    /// A file keeps its choices while it stays selected, alone or with others; out of the selection it forgets them and starts with the last choice made anywhere.
    func testChoicesLastAsLongAsTheFileIsSelected() async throws {
        let fixture = try RepositoryFixture()
        let tab = TabFixture(fixture.repo)
        defer { tab.context.lifecycle.close(); fixture.remove() }
        let files = try await openStack(tab, in: fixture.repo, selecting: 1)
        let diff = tab.controller.diff
        diff.switchImageMode(to: .swipe, of: diff.files[0])

        try await select(Array(files.prefix(2)), in: tab)
        XCTAssertEqual(diff.files.map(\.imageMode), [.swipe, .swipe], "the new file starts with the last choice")
        diff.switchImageMode(to: .onionSkin, of: diff.files[1])

        try fixture.repo.git("add", "words.txt")
        diff.reload()
        try await settle(tab)
        try await select(files.prefix(2) + [FileSelection(path: "words.txt", originalPath: nil, source: .staged)], in: tab)
        XCTAssertEqual(diff.files.prefix(2).map(\.imageMode), [.swipe, .onionSkin])

        try await select([files[0]], in: tab)
        XCTAssertEqual(diff.file?.imageMode, .swipe)

        try await select([files[1]], in: tab)
        diff.switchImageMode(to: .text, of: diff.files[0])
        try await select([files[0]], in: tab)
        XCTAssertEqual(diff.file?.imageMode, .text, "it left the selection")
        diff.switchImageMode(to: .swipe, of: diff.files[0])
        tab.controller.showGraph()
        tab.context.app.persistence.defaults.set(ImageDiffMode.onionSkin.rawValue, forKey: "imageDiffMode")
        try await select([files[0]], in: tab)
        XCTAssertEqual(diff.file?.imageMode, .onionSkin, "the graph selects no file")
    }

    /// Too many files to stack show only their count, but stay selected.
    func testChoicesOutlastASelectionTooLargeToStack() async throws {
        let fixture = try RepositoryFixture()
        let tab = TabFixture(fixture.repo)
        defer { tab.context.lifecycle.close(); fixture.remove() }
        let files = try await openStack(tab, in: fixture.repo, selecting: 2)
        let stack = tab.controller.diff
        stack.switchImageMode(to: .swipe, of: stack.files[0])
        stack.switchImageMode(to: .onionSkin, of: stack.files[1])

        let more = (0...Theme.Diff.maximumStacked).map { FileSelection(path: "more\($0).txt", originalPath: nil, source: .untracked) }
        try await select(files.prefix(2) + more, in: tab)
        XCTAssertTrue(stack.files.isEmpty)
        try await select(Array(files.prefix(2)), in: tab)

        XCTAssertEqual(stack.files.map(\.imageMode), [.swipe, .onionSkin])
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
        let window = Snapshot.window(for: diff.view, size: CGSize(width: 600, height: 400), appearance: .aqua)
        defer { window.close() }
        diff.show([FileSelection(path: "leaf.svg", originalPath: nil, source: .unstaged)])
        try await waitUntil { diff.selection != nil }
        window.layoutIfNeeded()
        func showsImage() -> Bool { diff.text.placeholder(ofFile: 0) is ImageDiffView && diff.text.overview.isHidden }
        XCTAssertTrue(showsImage())
        diff.switchImageMode(to: .text, of: diff.files[0])
        XCTAssertFalse(showsImage())
        XCTAssertFalse(diff.text.overview.isHidden)
        XCTAssertTrue(diff.viewer.textView.string.contains("olive"))
        diff.switchImageMode(to: .swipe, of: diff.files[0])
        XCTAssertTrue(showsImage())
    }

    /// An image takes the height of the view, also among other files, and follows it.
    func testImagesAreAsTallAsTheView() async throws {
        let fixture = try RepositoryFixture()
        let tab = TabFixture(fixture.repo)
        defer { tab.context.lifecycle.close(); fixture.remove() }
        let files = try await openStack(tab, in: fixture.repo, selecting: 0)
        let diff = tab.controller.diff
        let window = Snapshot.window(for: diff.view, size: CGSize(width: 700, height: 400), appearance: .aqua)
        defer { window.close() }
        for shown in [Array(files.prefix(1)), files] {
            diff.show(shown)
            try await waitUntil { diff.files.count == shown.count && !diff.model.isReading }
            for height in [400, 600] as [CGFloat] {
                window.setContentSize(CGSize(width: 700, height: height))
                window.layoutIfNeeded()
                let bar = shown.count > 1 ? Theme.Diff.headerHeight : 0
                XCTAssertEqual(diff.text.placeholder(ofFile: 0)?.frame.height, height - bar - Theme.Diff.headerHeight, "\(shown.count) files at \(height)")
            }
        }
    }

    private static func svg(_ fill: String) -> String { "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"64\" height=\"64\">\n  <circle cx=\"32\" cy=\"32\" r=\"24\" fill=\"\(fill)\"/>\n</svg>\n" }
}

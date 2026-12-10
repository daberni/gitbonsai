import Foundation
import GitBonsaiTestSupport
import GitEngine
import System
import XCTest
@testable import GitBonsaiCore

/// The rules every diff view follows, for one file and for several stacked: what a new selection shows, which files a reload drops, and how reads that replace each other combine.
@MainActor
final class DiffViewModelTests: XCTestCase {
    private var fixture: FixtureRepo!
    private var model: DiffViewModel!
    private var updates: [DiffViewModel.Update] = []

    override func setUp() async throws {
        fixture = try FixtureRepo()
        for name in ["one.txt", "two.txt", "clean.txt", "spaces.txt"] { try fixture.write(name, "a b\n") }
        try fixture.git("add", "-A")
        try fixture.commit("base", file: "base.txt", contents: "x\n")
        try fixture.write("one.txt", "one\n")
        try fixture.write("two.txt", "two\n")
        try fixture.write("spaces.txt", "a  b\n")
        let defaults = UserDefaults(suiteName: "app.gitbonsai.tests.\(UUID().uuidString)")!
        let worktree = Worktree(path: FilePath(fixture.path), head: nil, isMain: true, repository: Repository(commonDirectory: FilePath(fixture.url.appendingPathComponent(".git").path)))
        model = DiffViewModel(worktree: worktree, trace: TraceSink(subsystem: "app.gitbonsai.tests"), preferences: DiffPreferences(defaults: defaults))
        model.onEvent = { [weak self] event in
            if case .read(let update) = event { self?.updates.append(update) }
        }
    }

    override func tearDown() async throws {
        fixture.remove()
    }

    private func file(_ path: String) -> FileSelection {
        FileSelection(path: path, originalPath: nil, source: .unstaged)
    }

    private func nextUpdate() async throws -> DiffViewModel.Update {
        let count = updates.count
        try await waitUntil { self.updates.count > count }
        return updates[count]
    }

    func testNewSelectionShowsEveryFileEvenWithoutChanges() async throws {
        model.show([file("one.txt"), file("clean.txt")])
        let update = try await nextUpdate()

        XCTAssertEqual(update.scroll, .start(sideways: true))
        XCTAssertTrue(update.gone.isEmpty)
        XCTAssertNotNil(try update.results[file("one.txt")]?.get().diff)
        XCTAssertNil(try XCTUnwrap(update.results[file("clean.txt")]).get().diff, "shows No changes")
    }

    func testReloadDropsEveryFileWithoutChangesAtOnce() async throws {
        model.show([file("one.txt"), file("two.txt"), file("spaces.txt")])
        _ = try await nextUpdate()
        try fixture.git("add", "one.txt", "two.txt")

        model.reload()
        let update = try await nextUpdate()

        XCTAssertEqual(Set(update.gone), [file("one.txt"), file("two.txt")])
        XCTAssertEqual(Array(update.results.keys), [file("spaces.txt")])
        XCTAssertEqual(model.files, [file("spaces.txt")])
    }

    /// A file whose only change is whitespace has no diff under the filter, yet it still has changes, so a reload keeps it.
    func testWhitespaceFilterKeepsFilesWithOnlyLeftOutChanges() async throws {
        model.setOptions(DiffOptions(whitespace: DiffWhitespace(ignoring: .changes)))
        model.show([file("spaces.txt")])
        _ = try await nextUpdate()

        model.reload()
        let update = try await nextUpdate()

        XCTAssertTrue(update.gone.isEmpty)
        XCTAssertEqual(try update.results[file("spaces.txt")]?.get().onlyLeftOut, true)
    }

    /// Staging some lines of a new file puts it in the index: the diff follows it to its unstaged changes; with every line staged it leaves, as a fully staged file does.
    func testReloadFollowsANewFileToItsUnstagedChanges() async throws {
        let new = FileSelection(path: "new.txt", originalPath: nil, source: .untracked)
        try fixture.write("new.txt", "first\nsecond\n")
        model.show([new])
        _ = try await nextUpdate()
        try fixture.write("new.txt", "first\n")
        try fixture.git("add", "new.txt")
        try fixture.write("new.txt", "first\nsecond\n")

        model.reload()
        let update = try await nextUpdate()

        XCTAssertTrue(update.gone.isEmpty)
        XCTAssertEqual(update.moved, [new: file("new.txt")])
        XCTAssertNotNil(try update.results[file("new.txt")]?.get().diff)
        XCTAssertEqual(model.files, [file("new.txt")])

        model.show([new])
        _ = try await nextUpdate()
        try fixture.git("add", "new.txt")
        model.reload()
        let staged = try await nextUpdate()

        XCTAssertEqual(staged.gone, [new])
        XCTAssertTrue(staged.moved.isEmpty)
    }

    /// A reload that replaces the read of a new selection keeps that read's promise: every file shows, from the top.
    func testReloadDuringTheFirstReadDropsNothing() async throws {
        try fixture.git("add", "one.txt")
        model.show([file("one.txt"), file("two.txt")])
        model.reload()
        let update = try await nextUpdate()

        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(update.scroll, .start(sideways: true))
        XCTAssertTrue(update.gone.isEmpty)
        XCTAssertEqual(Set(update.results.keys), [file("one.txt"), file("two.txt")])
    }
}

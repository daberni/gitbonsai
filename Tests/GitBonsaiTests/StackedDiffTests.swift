import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Stacked diffs of working directory files after the index changed.
@MainActor
final class StackedDiffTests: XCTestCase {
    /// Files that left the unstaged side together leave the stack in one step, so the stack and the file list change once, not once per file.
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
        var removals: [[FileSelection]] = []
        stack.onFilesGone = { removals.append($0) }
        let files = names.map { FileSelection(path: $0, originalPath: nil, source: .unstaged) }
        stack.show(files)
        try await waitUntil { stack.parts.count == 3 && stack.parts.allSatisfy { $0.selection != nil } }

        try repo.git("add", "one.txt", "two.txt")
        stack.reload()
        try await waitUntil { stack.files.count == 1 }

        XCTAssertEqual(removals.count, 1)
        XCTAssertEqual(Set(removals.first ?? []), Set(files.prefix(2)))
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
}

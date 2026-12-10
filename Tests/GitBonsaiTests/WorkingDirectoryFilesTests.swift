import GitBonsaiTestSupport
import GitEngine
import System
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// The working directory's file list: untracked files read as added ones, with their line count, and sort in by path among the changed files.
@MainActor
final class WorkingDirectoryFilesTests: XCTestCase {
    private var repo: FixtureRepo!

    override func setUp() async throws {
        repo = try FixtureRepo(name: "workdir-files")
        try repo.write("a.txt", "one\n")
        try repo.write("c.txt", "three\n")
        try repo.write("y.txt", "why\n")
        try repo.commit("first", file: "z.txt", contents: "zed\n")
    }

    override func tearDown() async throws {
        repo.remove()
        try await super.tearDown()
    }

    func testUntrackedFilesSortInAsAddedFilesWithTheirLineCount() async throws {
        try repo.write("a.txt", "one\nmore\n")
        try repo.write("c.txt", "three\nmore\n")
        try repo.write("b-new.txt", "1\n2\n3")
        try repo.write("z.txt", "zed\nstaged\n")
        try repo.write("y.txt", "why\nstaged\n")
        _ = try repo.git("add", "z.txt", "y.txt")
        let worktree = try await Worktree.open(containing: FilePath(repo.path))
        let status = try await worktree.status()
        let controller = DetailFilesController(model: DetailViewModel(worktree: worktree))
        let list = controller.makeList()
        controller.loadWorkingDirectory(status: status, into: list, isUpdate: false)
        try await waitUntil { list.models.contains { $0.selection.path == "b-new.txt" && $0.stat != nil } }

        let unstaged = list.models.filter { $0.selection.source == .unstaged || $0.selection.source == .untracked }
        XCTAssertEqual(unstaged.map(\.selection.path), ["a.txt", "b-new.txt", "c.txt"])
        let staged = list.models.filter { $0.selection.source == .staged }
        XCTAssertEqual(staged.map(\.selection.path), ["y.txt", "z.txt"])

        let untracked = try XCTUnwrap(unstaged.first { $0.selection.path == "b-new.txt" })
        XCTAssertEqual(untracked.letter, "A")
        XCTAssertEqual(untracked.stat, DiffStat(added: 3, removed: 0))
        XCTAssertNil(untracked.note)
    }
}

import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

/// A commit compared with the working tree: staged and unstaged changes together, renames detected, untracked files listed as added.
final class WorkingTreeCompareTests: XCTestCase {
    /// `first` has keep.txt, move.txt and staged.txt; `second` changes keep.txt. HEAD is `second`; the comparison runs against `first`.
    private func makeRepo() throws -> (repo: FixtureRepo, first: ObjectName) {
        let repo = try FixtureRepo()
        try repo.write("move.txt", "one\ntwo\nthree\nfour\nfive\n")
        try repo.write("staged.txt", "base\n")
        let first = try repo.commit("first", file: "keep.txt", contents: "first\n")
        try repo.commit("second", file: "keep.txt", contents: "second\n")
        return (repo, first)
    }

    func testListsCommittedStagedUnstagedRenamedAndUntrackedFiles() async throws {
        let (repo, first) = try makeRepo()
        defer { repo.remove() }
        try repo.write("staged.txt", "base\nstaged\n")
        try repo.git("add", "staged.txt")
        try repo.write("keep.txt", "second\nunstaged\n")
        try repo.git("mv", "move.txt", "moved.txt")
        try repo.write("new file ü.txt", "a\nb\n")

        let comparison = try await repo.worktree.workingTreeComparison(with: first)

        let byPath = Dictionary(uniqueKeysWithValues: comparison.tracked.map { ($0.path, $0) })
        XCTAssertEqual(byPath["keep.txt"]?.state, .modified)
        XCTAssertEqual(byPath["keep.txt"]?.stat, DiffStat(added: 2, removed: 1))
        XCTAssertEqual(byPath["staged.txt"]?.stat, DiffStat(added: 1, removed: 0))
        XCTAssertEqual(byPath["moved.txt"]?.state, .renamed)
        XCTAssertEqual(byPath["moved.txt"]?.originalPath, "move.txt")
        XCTAssertEqual(comparison.untracked, [ChangedFile(path: "new file ü.txt", originalPath: nil, state: .added, stat: DiffStat(added: 2, removed: 0))])
    }

    func testIgnoredFilesStayOut() async throws {
        let (repo, first) = try makeRepo()
        defer { repo.remove() }
        try repo.write(".gitignore", "*.log\n")
        try repo.write("debug.log", "noise\n")

        let comparison = try await repo.worktree.workingTreeComparison(with: first)

        XCTAssertEqual(comparison.untracked.map(\.path), [".gitignore"])
    }

    func testDiffOfATrackedFileShowsCommittedAndUncommittedChanges() async throws {
        let (repo, first) = try makeRepo()
        defer { repo.remove() }
        try repo.write("keep.txt", "second\nunstaged\n")

        let diff = try await repo.worktree.diff(of: "keep.txt", in: .workingTree(base: first))

        let lines = try XCTUnwrap(diff).hunks.flatMap(\.lines).map(\.text)
        XCTAssertEqual(lines, ["first", "second", "unstaged"])
    }

    func testDiffOfARenamedFileNamesItsOldPath() async throws {
        let (repo, first) = try makeRepo()
        defer { repo.remove() }
        try repo.git("mv", "move.txt", "moved.txt")

        let diff = try await repo.worktree.diff(of: "moved.txt", originalPath: "move.txt", in: .workingTree(base: first))

        XCTAssertEqual(diff?.oldPath, "move.txt")
        XCTAssertEqual(diff?.path, "moved.txt")
    }

    func testDiffOfAnUntrackedFileReadsAsAdded() async throws {
        let (repo, first) = try makeRepo()
        defer { repo.remove() }
        try repo.write("fresh.txt", "hello\n")

        let diff = try await repo.worktree.diff(of: "fresh.txt", in: .workingTree(base: first))

        XCTAssertEqual(diff?.isNew, true)
        XCTAssertEqual(diff?.hunks.flatMap(\.lines).map(\.text), ["hello"])
    }
}

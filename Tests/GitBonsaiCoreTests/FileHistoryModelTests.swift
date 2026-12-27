import Foundation
import GitBonsaiTestSupport
import GitEngine
import System
import XCTest
@testable import GitBonsaiCore

/// What the history window of a file lists and selects, against real repositories: opened from the working directory or an old commit, after renames, and while the repository moves on.
@MainActor
final class FileHistoryModelTests: XCTestCase {
    private var fixture: FixtureRepo!
    private var state: RepositoryState!
    private let text = (1...12).map { "line \($0)\n" }.joined()

    override func setUp() async throws {
        fixture = try FixtureRepo()
        let worktree = Worktree(path: FilePath(fixture.path), head: nil, isMain: true, repository: Repository(commonDirectory: FilePath(fixture.url.appendingPathComponent(".git").path)))
        state = RepositoryState(worktree: worktree, order: .date, pullRequests: nil)
    }

    override func tearDown() async throws {
        fixture.remove()
    }

    private func readStatus() async throws {
        _ = state.apply(state.snapshot, status: try await state.worktree.status(), operationProgress: nil)
    }

    private func commit(_ id: ObjectName) async throws -> Commit {
        for try await commit in state.worktree.log() where commit.id == id { return commit }
        throw XCTSkip("no commit \(id)")
    }

    private func open(_ path: String, _ source: DiffSource, originalPath: String? = nil) async throws -> FileHistoryModel {
        try await readStatus()
        let start = try XCTUnwrap(FileHistoryModel.Start(FileSelection(path: path, originalPath: originalPath, source: source), status: state.status))
        let model = FileHistoryModel(state: state, start: start)
        model.open(start)
        try await waitUntil { !model.isBusy }
        return model
    }

    private func refresh(_ model: FileHistoryModel) async throws {
        try await readStatus()
        model.refresh()
        try await waitUntil { !model.isBusy }
    }

    private func ids(_ model: FileHistoryModel) -> [FileHistoryModel.Entry.ID] { model.entries.map(\.id) }

    func testOldCommitListsTheChangesAfterItUnderTodaysName() async throws {
        let first = try fixture.commit("add", file: "old.txt", contents: text)
        let second = try fixture.commit("edit", file: "old.txt", contents: text + "x\n")
        try fixture.git("mv", "old.txt", "new.txt")
        try fixture.git("commit", "-q", "-m", "rename")
        // Another file takes the old name; it is not the one that was opened.
        try fixture.commit("another", file: "old.txt", contents: "something else\n")
        let last = try fixture.commit("edit again", file: "new.txt", contents: text + "y\n")
        try fixture.write("new.txt", text + "z\n")

        let model = try await open("old.txt", .commit(try await commit(second)))

        XCTAssertEqual(ids(model), [.uncommitted, .commit(last), .commit(try fixture.objectName("HEAD~2")), .commit(second), .commit(first)])
        XCTAssertEqual(model.selected?.id, .commit(second))
        XCTAssertEqual(model.path, "new.txt")
    }

    func testStagedRenameKeepsTheHistoryOfTheOldName() async throws {
        let added = try fixture.commit("add", file: "old.txt", contents: text)
        try fixture.git("mv", "old.txt", "new.txt")

        let model = try await open("new.txt", .unstaged)

        XCTAssertEqual(ids(model), [.uncommitted, .commit(added)])
        XCTAssertEqual(model.selected?.selection, FileSelection(path: "new.txt", originalPath: "old.txt", source: .workingTree(base: added)))
    }

    func testCommittingTheChangesReplacesTheirEntry() async throws {
        let added = try fixture.commit("add", file: "a.txt", contents: text)
        try fixture.git("mv", "a.txt", "b.txt")
        let model = try await open("b.txt", .staged, originalPath: "a.txt")
        XCTAssertEqual(model.selected?.id, .uncommitted)

        try fixture.git("commit", "-q", "-m", "rename")
        let renamed = try fixture.objectName("HEAD")
        try await refresh(model)

        XCTAssertEqual(ids(model), [.commit(renamed), .commit(added)])
        XCTAssertEqual(model.selected?.id, .commit(renamed), "the entry's neighbour takes over")

        // An amended commit leaves HEAD's history; the list goes on with the new one.
        try fixture.git("commit", "-q", "--amend", "-m", "rename better")
        let amended = try fixture.objectName("HEAD")
        try await refresh(model)
        XCTAssertEqual(ids(model), [.commit(amended), .commit(added)])
        XCTAssertEqual(model.selected?.id, .commit(amended))
    }

    func testChangesThatComeAndGo() async throws {
        let added = try fixture.commit("add", file: "a.txt", contents: text)
        let model = try await open("a.txt", .commit(try await commit(added)))
        XCTAssertEqual(ids(model), [.commit(added)])

        try fixture.write("a.txt", "changed\n")
        try await refresh(model)
        XCTAssertEqual(ids(model), [.uncommitted, .commit(added)])
        XCTAssertEqual(model.selected?.id, .commit(added))

        model.select(.uncommitted)
        try fixture.git("checkout", "-q", "--", "a.txt")
        try await refresh(model)
        XCTAssertEqual(ids(model), [.commit(added)])
        XCTAssertEqual(model.selected?.id, .commit(added))
    }

    func testCommitOnAnotherBranchStartsItsOwnList() async throws {
        let base = try fixture.commit("base", file: "a.txt", contents: text)
        try fixture.git("switch", "-q", "-c", "other")
        let other = try fixture.commit("other", file: "a.txt", contents: text + "other\n")
        let otherCommit = try await commit(other)
        try fixture.git("switch", "-q", "-")
        try fixture.commit("main", file: "a.txt", contents: text + "main\n")
        try fixture.write("a.txt", "changed\n")

        let model = try await open("a.txt", .commit(otherCommit))

        XCTAssertEqual(ids(model), [.commit(other), .commit(base)])
        XCTAssertEqual(model.selected?.id, .commit(other))
    }

    /// git blames the parent commit, which need not have changed the file.
    func testPreviousVersionSelectsTheCommitThatMadeIt() async throws {
        let added = try fixture.commit("add", file: "a.txt", contents: text)
        let unrelated = try fixture.commit("unrelated", file: "b.txt")
        let edited = try fixture.commit("edit", file: "a.txt", contents: text + "x\n")
        let model = try await open("a.txt", .commit(try await commit(edited)))

        model.select(Blame.Version(commit: unrelated, path: "a.txt"))
        try await waitUntil { !model.isBusy }

        XCTAssertEqual(model.selected?.id, .commit(added))
        XCTAssertEqual(ids(model), [.commit(edited), .commit(added)])
    }

    /// `--follow` keeps to one name, so a change made under the old name on a parallel branch is missing from its list; opened, it is listed all the same.
    func testOpenedCommitIsAlwaysListed() async throws {
        try fixture.commit("base", file: "old.txt", contents: text)
        try fixture.git("switch", "-q", "-c", "side")
        let side = try fixture.commit("side edit", file: "old.txt", contents: "side\n" + text)
        let sideCommit = try await commit(side)
        try fixture.git("switch", "-q", "-")
        try fixture.git("mv", "old.txt", "new.txt")
        try fixture.git("commit", "-q", "-m", "rename")
        try fixture.git("merge", "-q", "-m", "merge", "side")

        let model = try await open("old.txt", .commit(sideCommit))

        XCTAssertEqual(model.selected?.id, .commit(side))
        XCTAssertEqual(ids(model).filter { $0 == .commit(side) }.count, 1)
    }

    func testUntrackedFilesHaveNoHistory() async throws {
        let head = try fixture.commit("base", file: "a.txt")
        try fixture.write("new.txt", "new\n")
        try await readStatus()
        for source in [DiffSource.untracked, .workingTree(base: head), .added(commit: head)] {
            XCTAssertNil(FileHistoryModel.Start(FileSelection(path: "new.txt", originalPath: nil, source: source), status: state.status))
        }
    }

    func testFailedReadIsNoEmptyHistory() async throws {
        let added = try fixture.commit("add", file: "a.txt", contents: text)
        let commit = try await commit(added)
        let model = try await open("a.txt", .commit(commit))
        try FileManager.default.removeItem(at: fixture.url.appendingPathComponent(".git/objects"))
        model.retry()
        try await waitUntil { !model.isBusy }
        guard case .failed = model.phase else { return XCTFail("the failure is hidden") }
    }
}

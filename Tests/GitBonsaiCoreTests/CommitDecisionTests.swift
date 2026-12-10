import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

/// What each kind of commit writes, that an amend leaves an undo point, and that a refused commit is reported.
@MainActor
final class CommitDecisionTests: XCTestCase {
    private var repo: FixtureRepo!
    private var loaded: LoadedRepository!
    private var spy: CommitSpy!
    private var commit: CommitUseCase!

    override func setUp() async throws {
        repo = try FixtureRepo()
        _ = try repo.commit("a", file: "a.txt", contents: "a\n")
        _ = try repo.commit("b", file: "b.txt", contents: "b\n")
        loaded = try await LoadedRepository(repo)
        spy = CommitSpy()
        commit = CommitUseCase(context: loaded.context)
        commit.delegate = spy
    }

    override func tearDown() async throws {
        loaded.loader.close()
        repo.remove()
    }

    private func subjects() throws -> [String] {
        try repo.git("log", "--format=%s").split(separator: "\n").map(String.init)
    }

    func testAmendReplacesHeadAndLeavesAnUndoPoint() async throws {
        let parent = try repo.objectName("HEAD~1")
        await commit.run(.amend, message: "b, amended", signOff: false, amending: try repo.objectName("HEAD"))
        XCTAssertEqual(try subjects(), ["b, amended", "a"])
        XCTAssertEqual(try repo.objectName("HEAD~1"), parent)
        XCTAssertEqual(spy.succeeded, 1)
        XCTAssertEqual(spy.outcomes, [.succeeded])
        XCTAssertEqual(loaded.context.undoOffer?.operation, "git commit --amend")
    }

    func testCommitWritesOnlyStagedChanges() async throws {
        try repo.write("a.txt", "staged\n")
        _ = try repo.git("add", "a.txt")
        try repo.write("b.txt", "unstaged\n")
        await commit.run(.commit, message: "c", signOff: false)
        XCTAssertEqual(try subjects(), ["c", "b", "a"])
        XCTAssertEqual(try repo.git("show", "HEAD:a.txt").trimmingCharacters(in: .newlines), "staged")
        XCTAssertEqual(try repo.git("show", "HEAD:b.txt").trimmingCharacters(in: .newlines), "b")
        XCTAssertNil(loaded.context.undoOffer)
    }

    func testCommitAllIncludesTrackedAndUntrackedFiles() async throws {
        try repo.write("a.txt", "edited\n")
        try repo.write("new.txt", "new\n")
        await commit.run(.commitAll, message: "everything", signOff: false)
        XCTAssertEqual(try subjects().first, "everything")
        XCTAssertEqual(try repo.git("show", "HEAD:a.txt").trimmingCharacters(in: .newlines), "edited")
        XCTAssertEqual(try repo.git("show", "HEAD:new.txt").trimmingCharacters(in: .newlines), "new")
        XCTAssertEqual(spy.failures.count, 0)
    }

    func testCommitWithNothingStagedIsReportedAndWritesNothing() async throws {
        let head = try repo.objectName("HEAD")
        await commit.run(.commit, message: "empty", signOff: false)
        XCTAssertEqual(spy.failures.map(\.operation), [.commit])
        XCTAssertEqual(spy.succeeded, 0)
        XCTAssertEqual(spy.outcomes, [.failed])
        XCTAssertEqual(try repo.objectName("HEAD"), head)
    }

    func testAmendWithoutTheEditedCommitIsReportedAndWritesNothing() async throws {
        let head = try repo.objectName("HEAD")
        await commit.run(.amend, message: "lost", signOff: false, amending: nil)
        XCTAssertEqual(spy.failures.map(\.operation), [.amend])
        XCTAssertEqual(try repo.objectName("HEAD"), head)
    }
}

@MainActor
private final class CommitSpy: CommitDelegate {
    private(set) var succeeded = 0
    private(set) var failures: [(operation: CommitUseCase.Operation, failure: ActionRunner.Failure)] = []
    private(set) var outcomes: [UseCaseOutcome] = []

    func commitDidSucceed() { succeeded += 1 }
    func commitDidFail(_ operation: CommitUseCase.Operation, _ failure: ActionRunner.Failure) { failures.append((operation, failure)) }
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}

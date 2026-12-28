import GitBonsaiTestSupport
import System
import XCTest
@testable import GitBonsaiCore
@testable import GitEngine

final class StashRetryTests: XCTestCase {
    private func read(_ fixture: FixtureRepo, _ file: String) throws -> String {
        try String(contentsOf: fixture.url.appendingPathComponent(file), encoding: .utf8)
    }

    /// A cherry-pick that git refuses over a dirty file goes through with the changes set aside, and they come back merged.
    func testWithStashedChangesRunsTheBlockedCommandAndBringsTheChangesBack() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "a\nb\nc\n")
        try fixture.git("switch", "-q", "-c", "other")
        let pick = try fixture.commit("upper a", contents: "A\nb\nc\n")
        try fixture.git("switch", "-q", "main")
        try fixture.write("file.txt", "a\nb\nC\n")
        try fixture.write("new.txt", "untracked\n")
        let worktree = try await Worktree.open(containing: FilePath(fixture.path))
        let runner = GitRunner(repositoryPath: worktree.path, gitPath: worktree.gitPath)

        do {
            _ = try await runner.runWrite(["cherry-pick", pick.rawValue])
            XCTFail("git refuses to cherry-pick over the dirty file")
        } catch let error as GitError {
            XCTAssertEqual(error.kind, .localChangesInTheWay(["file.txt"]))
        }
        let (picked, left) = try await ActionRunner.withStashedChanges(in: worktree, message: "vor Cherry-pick") {
            _ = try await runner.runWrite(["cherry-pick", pick.rawValue])
            return try await worktree.commit(of: "HEAD")
        }

        XCTAssertEqual(picked, try fixture.objectName("HEAD"))
        XCTAssertNil(left)
        XCTAssertEqual(try read(fixture, "file.txt"), "A\nb\nC\n")
        XCTAssertEqual(try read(fixture, "new.txt"), "untracked\n")
        XCTAssertEqual(try fixture.git("log", "-1", "--format=%s"), "upper a")
        XCTAssertEqual(try fixture.git("stash", "list"), "")
    }

    func testWithStashedChangesKeepsTheStashWhenTheChangesConflict() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "a\n")
        try fixture.git("switch", "-q", "-c", "other")
        let pick = try fixture.commit("theirs", contents: "theirs\n")
        try fixture.git("switch", "-q", "main")
        try fixture.write("file.txt", "mine\n")
        let worktree = try await Worktree.open(containing: FilePath(fixture.path))
        let runner = GitRunner(repositoryPath: worktree.path, gitPath: worktree.gitPath)

        let (_, left) = try await ActionRunner.withStashedChanges(in: worktree, message: "vor Cherry-pick") { _ = try await runner.runWrite(["cherry-pick", pick.rawValue]) }

        XCTAssertEqual(left?.conflictedPaths, ["file.txt"])
        XCTAssertEqual(left?.stash, "vor Cherry-pick")
        XCTAssertEqual(try fixture.git("status", "--porcelain"), "UU file.txt")
        XCTAssertTrue(try fixture.git("stash", "list").hasSuffix("vor Cherry-pick"))
    }

    func testRetryThatStopsDuringCherryPickLeavesLocalFilesInTheStash() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "base\n")
        try fixture.git("switch", "-q", "-c", "incoming")
        let pick = try fixture.commit("incoming", contents: "incoming\n")
        try fixture.git("switch", "-q", "main")
        try fixture.commit("local commit", contents: "ours\n")
        try fixture.write("draft.txt", "uncommitted")
        let worktree = try await Worktree.open(containing: FilePath(fixture.path))
        let runner = GitRunner(repositoryPath: worktree.path, gitPath: worktree.gitPath)

        do {
            _ = try await ActionRunner.withStashedChanges(in: worktree, message: "before cherry-pick") {
                _ = try await runner.runWrite(["cherry-pick", pick.rawValue])
            }
            XCTFail("the cherry-pick should stop on a conflict")
        } catch let error as GitError {
            XCTAssertEqual(error.arguments, ["cherry-pick", pick.rawValue])
        }
        XCTAssertEqual(try fixture.objectName("CHERRY_PICK_HEAD"), pick)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.url.appendingPathComponent("draft.txt").path))
        XCTAssertEqual(try fixture.git("show", "stash@{0}^3:draft.txt"), "uncommitted")
    }

    func testWithStashedChangesPutsTheChangesBackWhenTheCommandFails() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "a\n")
        try fixture.write("file.txt", "mine\n")
        let worktree = try await Worktree.open(containing: FilePath(fixture.path))
        let runner = GitRunner(repositoryPath: worktree.path, gitPath: worktree.gitPath)

        do {
            _ = try await ActionRunner.withStashedChanges(in: worktree, message: "vor nichts") { _ = try await runner.runWrite(["cherry-pick", "no-such-commit"]) }
            XCTFail("the command's error is thrown")
        } catch is GitError {}
        XCTAssertEqual(try read(fixture, "file.txt"), "mine\n")
        XCTAssertEqual(try fixture.git("stash", "list"), "")
    }

    /// The failed command left an untracked file where the stash carries one, so popping the stash fails too; the error has to say where the changes are.
    func testWithStashedChangesNamesTheStashWhenPuttingBackFails() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", contents: "a\n")
        try fixture.write("untracked.txt", "mine\n")
        let worktree = try await Worktree.open(containing: FilePath(fixture.path))
        let runner = GitRunner(repositoryPath: worktree.path, gitPath: worktree.gitPath)

        let untracked = fixture.url.appendingPathComponent("untracked.txt")

        do {
            _ = try await ActionRunner.withStashedChanges(in: worktree, message: "vor nichts") {
                try "left by the command\n".write(to: untracked, atomically: true, encoding: .utf8)
                _ = try await runner.runWrite(["cherry-pick", "no-such-commit"])
            }
            XCTFail("the command's error is thrown")
        } catch let failure as StashedOperationFailure {
            let operationError = try XCTUnwrap(failure.operationError as? GitError)
            XCTAssertTrue(operationError.stderr.contains("no-such-commit"), operationError.stderr)
            let restoreError = try XCTUnwrap(failure.left.restoreError as? GitError)
            XCTAssertTrue(restoreError.stderr.contains("could not restore untracked files from stash"), restoreError.stderr)
            XCTAssertEqual(failure.left.stash, "vor nichts")
            XCTAssertEqual(try fixture.git("stash", "list", "--format=%gs"), "On main: vor nichts")
        }
        XCTAssertEqual(try read(fixture, "untracked.txt"), "left by the command\n")
        XCTAssertEqual(try fixture.git("show", "stash@{0}^3:untracked.txt"), "mine")
    }
}

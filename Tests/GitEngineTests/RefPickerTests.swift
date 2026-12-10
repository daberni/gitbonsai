import GitBonsaiTestSupport
import Foundation
import XCTest
@testable import GitEngine

final class RefPickerTests: XCTestCase {
    private var fixture: FixtureRepo!
    private var remote: FixtureRepo!

    override func setUpWithError() throws {
        fixture = try FixtureRepo()
        remote = try FixtureRepo(name: "remote")
    }

    override func tearDown() {
        fixture.remove()
        remote.remove()
    }

    func testCommitSummariesPeelAnnotatedTagsAndSkipTagsOfTrees() async throws {
        let first = try fixture.commit("first commit")
        try fixture.git("tag", "-a", "v1.0", "-m", "release message", first)
        let second = try fixture.commit("zweiter Commit mit Umlaut", file: "ü.txt")
        try fixture.git("tag", "light")
        try fixture.git("branch", "feature/ünï", first)
        try remote.git("init", "-q", "--bare", "origin.git")
        try fixture.git("remote", "add", "origin", remote.url.appendingPathComponent("origin.git").path)
        try fixture.git("push", "-q", "origin", "main")
        try fixture.git("remote", "set-head", "origin", "main")
        // A tag of a tree is no start point.
        try fixture.git("tag", "tree-tag", "HEAD^{tree}")

        let summaries = try await fixture.worktree.repository.refListing().commitSummaries

        XCTAssertNil(summaries["refs/tags/tree-tag"])
        let annotated = try XCTUnwrap(summaries["refs/tags/v1.0"])
        XCTAssertEqual(annotated.id, first)
        XCTAssertEqual(annotated.subject, "first commit")
        XCTAssertEqual(summaries["refs/tags/light"]?.id, second)
        XCTAssertEqual(summaries["refs/heads/feature/ünï"]?.id, first)
        XCTAssertEqual(summaries["refs/heads/main"]?.subject, "zweiter Commit mit Umlaut")
        let originMain = try XCTUnwrap(summaries["refs/remotes/origin/main"])
        XCTAssertEqual(originMain.date, ISO8601DateFormatter().date(from: "2024-01-01T12:00:00Z"))
    }

    func testCommitSummariesOfEmptyRepository() async throws {
        let summaries = try await fixture.worktree.repository.refListing().commitSummaries
        XCTAssertTrue(summaries.isEmpty)
    }

    func testCommitSummaryResolvesShortSHAAndRejectsOthers() async throws {
        let sha = try fixture.commit("subject line")
        let summary = await fixture.worktree.commitSummary(Revision(sha.short))
        XCTAssertEqual(summary?.id, sha)
        XCTAssertEqual(summary?.subject, "subject line")
        let none = await fixture.worktree.commitSummary("deadbeef")
        XCTAssertNil(none)
        let option = await fixture.worktree.commitSummary("--all")
        XCTAssertNil(option)
    }

    func testBranchNameValidation() async throws {
        try fixture.commit("one")
        try fixture.git("switch", "-q", "-c", "other")
        try fixture.git("switch", "-q", "main")
        let worktree = fixture.worktree
        let repository = worktree.repository
        for name in ["feature/x", "fix-1", "ünï"] {
            let valid = await repository.isValidBranchName(.localBranch(name))
            XCTAssertTrue(valid, name)
        }
        // "@{-1}" is a valid shorthand for the previous branch, but no name for a new one.
        for name in ["", "a..b", "with space", "-dash", "end.lock", "trailing/", "@{-1}", "a:b", "x~1"] {
            let valid = await repository.isValidBranchName(.localBranch(name))
            XCTAssertFalse(valid, name)
        }
    }
}

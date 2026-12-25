import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

/// Which branch counts as the default one, and how far another is from it.
final class DefaultBranchTests: XCTestCase {
    func testRemoteHeadComesBeforeLocalBranchesAndOriginBeforeOtherRemotes() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let repository = fixture.worktree.repository
        try fixture.commit("one")
        try fixture.git("branch", "-m", "main", "topic")
        var found = try await repository.defaultBranch()
        XCTAssertNil(found, "neither a remote nor main or master")
        let distance = try await repository.distanceFromDefaultBranch(.localBranch("topic"))
        XCTAssertNil(distance)

        try fixture.git("branch", "master")
        found = try await repository.defaultBranch()
        XCTAssertEqual(found, .localBranch("master"))
        try fixture.git("branch", "main")
        found = try await repository.defaultBranch()
        XCTAssertEqual(found, .localBranch("main"))

        for (remote, branch) in [("fork", "develop"), ("origin", "trunk")] {
            try fixture.git("update-ref", "refs/remotes/\(remote)/\(branch)", "topic")
            try fixture.git("symbolic-ref", "refs/remotes/\(remote)/HEAD", "refs/remotes/\(remote)/\(branch)")
            found = try await repository.defaultBranch()
            XCTAssertEqual(found, .remoteBranch(branch, on: Remote(remote)))
        }
    }

    func testCountsAheadAndBehindTheDefaultBranch() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("one")
        try fixture.git("switch", "-q", "-c", "feature/größe")
        try fixture.commit("own", file: "own.txt")
        try fixture.git("switch", "-q", "main")
        try fixture.commit("two")
        try fixture.commit("three")
        try fixture.git("branch", "gleich")
        try fixture.git("switch", "-q", "--orphan", "pages")
        try fixture.commit("unrelated", file: "p.txt")

        for (name, ahead, behind) in [("feature/größe", 1, 2), ("gleich", 0, 0), ("pages", 1, 3)] {
            let distance = try await fixture.worktree.repository.distanceFromDefaultBranch(.localBranch(name))
            XCTAssertEqual(distance, DefaultBranchDistance(defaultBranch: .localBranch("main"), ahead: ahead, behind: behind), name)
        }
        let own = try await fixture.worktree.repository.distanceFromDefaultBranch(.localBranch("main"))
        XCTAssertNil(own, "the default branch is not compared with itself")
    }
}

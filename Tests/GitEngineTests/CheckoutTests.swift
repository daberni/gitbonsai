import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

final class CheckoutTests: XCTestCase {
    private func currentBranch(_ fixture: FixtureRepo) throws -> String {
        try fixture.git("rev-parse", "--abbrev-ref", "HEAD")
    }

    func testRemoteBranchCreatesTrackingBranchOnceAndReusesItAfterwards() async throws {
        let upstream = try FixtureRepo(name: "upstream")
        defer { upstream.remove() }
        try upstream.commit("base")
        try upstream.git("switch", "-q", "-c", "feature/login")
        let remoteTip = try upstream.commit("feature work", file: "feature.txt")
        try upstream.git("switch", "-q", "main")

        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.git("remote", "add", "origin", upstream.path)
        try fixture.git("fetch", "-q", "origin")
        try fixture.git("switch", "-q", "-c", "main", "--track", "origin/main")
        let repo = Worktree(opening: fixture.path)

        try await repo.switchTo(.remoteBranch(remote: "origin", branch: .localBranch("feature/login")))
        XCTAssertEqual(try currentBranch(fixture), "feature/login")
        XCTAssertEqual(try fixture.git("rev-parse", "--abbrev-ref", "feature/login@{upstream}"), "origin/feature/login")

        let localTip = try fixture.commit("local only", file: "local.txt")
        try await repo.switchTo(.localBranch(.localBranch("main")))
        XCTAssertEqual(try currentBranch(fixture), "main")

        try await repo.switchTo(.remoteBranch(remote: "origin", branch: .localBranch("feature/login")))
        XCTAssertEqual(try fixture.objectName("HEAD"), localTip, "the existing local branch must be reused, not reset to the remote tip")

        try await repo.switchTo(.commit(remoteTip))
        XCTAssertEqual(try currentBranch(fixture), "HEAD")
        XCTAssertEqual(try fixture.objectName("HEAD"), remoteTip)
    }

    private func contents(_ fixture: FixtureRepo, _ path: String) throws -> String {
        try String(contentsOf: fixture.url.appendingPathComponent(path), encoding: .utf8)
    }

    func testDivergedBranchRefusesTheFastForwardAndKeepsChanges() async throws {
        let upstream = try FixtureRepo(name: "upstream")
        defer { upstream.remove() }
        try upstream.commit("base")
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.git("remote", "add", "origin", upstream.path)
        try fixture.git("fetch", "-q", "origin")
        try fixture.git("switch", "-q", "-c", "main", "--track", "origin/main")
        try fixture.commit("local only", file: "local.txt")
        try fixture.git("switch", "-q", "-c", "work")
        try upstream.commit("remote work", file: "remote.txt")
        try fixture.git("fetch", "-q", "origin")
        try fixture.write("untracked.txt", "new\n")
        let repo = Worktree(opening: fixture.path)

        let result = try await repo.repository.fastForward(.localBranch("main"), to: Ref.remoteBranch("main", on: "origin").revision)
        guard case .diverged = result.outcome else { return XCTFail("a diverged branch cannot fast-forward, got \(result.outcome)") }
        XCTAssertEqual(try currentBranch(fixture), "work")
        XCTAssertEqual(try contents(fixture, "untracked.txt"), "new\n")
        XCTAssertEqual(try fixture.git("stash", "list"), "")
    }

    /// `topic` and the commit it should fast-forward to have both moved on, so `merge --ff-only` refuses after the switch.
    private func divergedTopic(_ fixture: FixtureRepo) throws -> ObjectName {
        try fixture.commit("base", file: "shared.txt", contents: "base\n")
        try fixture.git("switch", "-q", "-c", "topic")
        try fixture.commit("topic only", file: "topic.txt")
        try fixture.git("switch", "-q", "-c", "elsewhere", "main")
        let other = try fixture.commit("elsewhere only", file: "elsewhere.txt")
        try fixture.git("switch", "-q", "main")
        return other
    }

    func testARefusedFastForwardLeavesTheBranchAndTheWorkingTree() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let target = try divergedTopic(fixture)
        try fixture.write("shared.txt", "edited\n")
        try fixture.write("untracked.txt", "new\n")

        let result = try await fixture.worktree.repository.fastForward(.localBranch("topic"), to: target.revision)
        XCTAssertEqual(result.outcome, .diverged(ahead: 1, behind: 1))
        XCTAssertEqual(try currentBranch(fixture), "main")
        XCTAssertEqual(try contents(fixture, "shared.txt"), "edited\n")
        XCTAssertEqual(try contents(fixture, "untracked.txt"), "new\n")
        XCTAssertEqual(try fixture.git("stash", "list"), "")
    }

    /// A post-checkout hook records every switch: a refused fast-forward must not touch the working tree at all.
    func testARefusedFastForwardNeverSwitchesAndLeavesTheBranch() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let target = try divergedTopic(fixture)
        let topic = try fixture.objectName("topic")
        let hook = fixture.url.appendingPathComponent(".git/hooks/post-checkout")
        try "#!/bin/sh\n[ \"$3\" = 1 ] && touch .git/switched\nexit 0\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try fixture.write("shared.txt", "edited\n")

        let result = try await fixture.worktree.repository.fastForward(.localBranch("topic"), to: target.revision)
        guard case .diverged = result.outcome else { return XCTFail("a fast-forward of diverged branches succeeded") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.url.appendingPathComponent(".git/switched").path), "no branch switch ran")
        XCTAssertEqual(try fixture.objectName("topic"), topic)
        XCTAssertEqual(try currentBranch(fixture), "main")
        XCTAssertEqual(try contents(fixture, "shared.txt"), "edited\n")
        XCTAssertEqual(try fixture.git("stash", "list"), "")
    }

    func testFastForwardOfTheCurrentBranchStaysOnIt() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", file: "shared.txt", contents: "base\n")
        try fixture.git("switch", "-q", "-c", "ahead")
        let ahead = try fixture.commit("ahead", file: "ahead.txt")
        try fixture.git("switch", "-q", "main")

        _ = try await fixture.worktree.integrate(ahead.revision, mode: .fastForwardOnly)

        XCTAssertEqual(try currentBranch(fixture), "main")
        XCTAssertEqual(try fixture.objectName("HEAD"), ahead)
    }
}

import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

/// Pulling a local branch that is not checked out in the working tree, against a local bare remote.
final class FastForwardBranchTests: XCTestCase {
    /// `local` has main checked out and a `feature` branch that tracks origin/feature; `other` moves the remote's feature on its own.
    private struct Setup {
        let copy: CachedFixture
        var remote: FixtureRepo { copy.repo("remote") }
        var local: FixtureRepo { copy.repo("local") }
        var other: FixtureRepo { copy.repo("other") }
        var bare: String { remote.path + "/bare.git" }

        func remove() { copy.remove() }

        /// A new commit on the remote's feature branch, pushed from `other`.
        @discardableResult
        func advanceRemoteFeature(_ message: String = "theirs") throws -> ObjectName {
            try other.git("switch", "-q", "feature")
            let sha = try other.commit(message, file: "\(message).txt")
            try other.git("push", "-q", "origin", "feature")
            return sha
        }
    }

    private func makeSetup() throws -> Setup {
        let copy = try CachedFixture("fast-forward-branch") { folder, _ in
            let remote = try FixtureRepo(at: folder.appendingPathComponent("remote"))
            try remote.commit("base")
            try remote.git("branch", "feature")
            let bare = remote.path + "/bare.git"
            try remote.git("clone", "-q", "--bare", remote.path, bare)
            for name in ["local", "other"] {
                let clone = try FixtureRepo(at: folder.appendingPathComponent(name))
                try clone.git("remote", "add", "origin", bare)
                try clone.git("fetch", "-q", "origin")
                try clone.git("reset", "-q", "--hard", "origin/main")
                try clone.git("branch", "-q", "--set-upstream-to=origin/main", "main")
                try clone.git("branch", "-q", "--track", "feature", "origin/feature")
            }
        }
        return Setup(copy: copy)
    }

    /// The fetch waits on the network but touches neither the index nor the files.
    func testStagingDoesNotWaitForASlowPullOfAnotherBranch() async throws {
        let setup = try makeSetup()
        defer { setup.remove() }
        try setup.advanceRemoteFeature()
        try setup.local.git("config", "remote.origin.uploadpack", "sleep 3; git-upload-pack")
        let worktree = setup.local.worktree

        let pull = Task { try await worktree.repository.fastForwardToUpstream(.localBranch("feature")) }
        try await Task.sleep(for: .milliseconds(300))
        try setup.local.write("new.txt", "new\n")
        let started = Date()
        try await worktree.stage(["new.txt"])
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        let result = try await pull.value
        XCTAssertEqual(result.outcome, .fastForwarded(commits: 1))
    }

    func testFastForwardsABranchThatIsCheckedOutNowhere() async throws {
        let setup = try makeSetup()
        defer { setup.remove() }
        let head = try setup.local.objectName("HEAD")
        let theirs = try setup.advanceRemoteFeature()

        let result = try await setup.local.worktree.repository.fastForwardToUpstream(.localBranch("feature"))

        XCTAssertEqual(result.outcome, .fastForwarded(commits: 1))
        XCTAssertEqual(try setup.local.objectName("refs/heads/feature"), theirs)
        XCTAssertEqual(try setup.local.objectName("refs/remotes/origin/feature"), theirs, "the fetch updates the remote-tracking branch too")
        XCTAssertEqual(try setup.local.objectName("HEAD"), head)
        XCTAssertEqual(try setup.local.git("symbolic-ref", "--short", "HEAD"), "main")
    }

    func testPullsABranchCheckedOutInALinkedWorktreeInsideThatWorktree() async throws {
        let setup = try makeSetup()
        defer { setup.remove() }
        let worktree = setup.local.path + "-feature"
        try setup.local.git("worktree", "add", "-q", worktree, "feature")
        defer { try? FileManager.default.removeItem(atPath: worktree) }
        let theirs = try setup.advanceRemoteFeature()

        let found = try await setup.local.worktree.repository.worktree(checkingOut: .localBranch("feature"))
        let owner = try XCTUnwrap(found)
        XCTAssertEqual(URL(fileURLWithPath: owner.path.string).resolvingSymlinksInPath().path, URL(fileURLWithPath: worktree).resolvingSymlinksInPath().path)
        let result = try await owner.pull(PullVariant(mode: .fastForwardOnly))

        XCTAssertEqual(result.outcome, .fastForwarded(commits: 1))
        XCTAssertTrue(result.commandLine?.contains("pull --no-rebase --ff-only") == true, result.commandLine ?? "")
        // The worktree's files moved with the branch, which a bare ref update would not do.
        XCTAssertEqual(try FixtureRepo(existing: URL(fileURLWithPath: worktree)).objectName("HEAD"), theirs)
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktree + "/theirs.txt"))
        XCTAssertEqual(try setup.local.git("status", "--porcelain", "--untracked-files=no"), "")
    }

    func testPullInALinkedWorktreeCarriesItsLocalChanges() async throws {
        let setup = try makeSetup()
        defer { setup.remove() }
        let worktree = setup.local.path + "-feature"
        try setup.local.git("worktree", "add", "-q", worktree, "feature")
        defer { try? FileManager.default.removeItem(atPath: worktree) }
        let linked = FixtureRepo(existing: URL(fileURLWithPath: worktree))
        try linked.write("file.txt", "edited\n")
        try linked.write("notes.txt", "untracked\n")
        // Writes file.txt on the remote, which collides with the edit.
        try setup.advanceRemoteFeature("file")

        let result = try await Worktree(opening: worktree).pull(PullVariant(mode: .fastForwardOnly))

        XCTAssertEqual(result.outcome, .fastForwarded(commits: 1))
        XCTAssertTrue(result.localChangesConflicted)
        XCTAssertTrue(result.commandLine?.contains("--autostash") == true, result.commandLine ?? "")
        XCTAssertEqual(try linked.git("status", "--porcelain"), "UU file.txt\n?? notes.txt")
        XCTAssertTrue(try linked.git("stash", "list").hasSuffix("autostash"))
    }

    func testRefusesADivergedBranchAndReportsBothCounts() async throws {
        let setup = try makeSetup()
        defer { setup.remove() }
        try setup.advanceRemoteFeature("one")
        try setup.advanceRemoteFeature("two")
        try setup.local.git("switch", "-q", "feature")
        let mine = try setup.local.commit("mine", file: "mine.txt")
        try setup.local.git("switch", "-q", "main")

        let result = try await setup.local.worktree.repository.fastForwardToUpstream(.localBranch("feature"))

        XCTAssertEqual(result.outcome, .diverged)
        XCTAssertEqual(try setup.local.objectName("refs/heads/feature"), mine)
        XCTAssertEqual(try setup.local.git("rev-list", "--merges", "--count", "refs/heads/feature"), "0")
    }

    func testRefusesADivergedBranchInALinkedWorktree() async throws {
        let setup = try makeSetup()
        defer { setup.remove() }
        try setup.advanceRemoteFeature()
        let worktree = setup.local.path + "-feature"
        try setup.local.git("worktree", "add", "-q", worktree, "feature")
        defer { try? FileManager.default.removeItem(atPath: worktree) }
        let mine = try FixtureRepo(existing: URL(fileURLWithPath: worktree)).commit("mine", file: "mine.txt")

        do {
            try await Worktree(opening: worktree).pull(PullVariant(mode: .fastForwardOnly))
            XCTFail("a fast-forward-only pull of a diverged branch must refuse")
        } catch let error as GitError {
            XCTAssertEqual(error.kind, .divergedPull, error.stderr)
        }
        XCTAssertEqual(try setup.local.objectName("refs/heads/feature"), mine)
    }

    func testABranchWithNothingNewIsUpToDateAlsoWhenItIsAhead() async throws {
        let setup = try makeSetup()
        defer { setup.remove() }
        let before = try setup.local.objectName("refs/heads/feature")
        let unchanged = try await setup.local.worktree.repository.fastForwardToUpstream(.localBranch("feature"))
        XCTAssertEqual(unchanged.outcome, .upToDate(ahead: 0))
        XCTAssertEqual(try setup.local.objectName("refs/heads/feature"), before)

        try setup.local.git("switch", "-q", "feature")
        let mine = try setup.local.commit("mine", file: "mine.txt")
        try setup.local.git("switch", "-q", "main")
        let ahead = try await setup.local.worktree.repository.fastForwardToUpstream(.localBranch("feature"))
        XCTAssertEqual(ahead.outcome, .upToDate(ahead: 1))
        XCTAssertEqual(try setup.local.objectName("refs/heads/feature"), mine, "a branch ahead of its upstream must not be rewound")
    }

    func testABranchWithoutUpstreamIsRefused() async throws {
        let setup = try makeSetup()
        defer { setup.remove() }
        try setup.local.git("branch", "-q", "loose")
        do {
            _ = try await setup.local.worktree.repository.fastForwardToUpstream(.localBranch("loose"))
            XCTFail("a branch without upstream has nothing to pull")
        } catch let error as FastForwardError {
            XCTAssertEqual(error, .noUpstream(branch: .localBranch("loose")))
        }
    }

    /// Which worktree has a branch checked out decides where it moves; the caller asks before it fast-forwards.
    func testTheWorktreeCheckingOutABranchIsFound() async throws {
        let setup = try makeSetup()
        defer { setup.remove() }
        let worktree = setup.local.path + "-feature"
        try setup.local.git("worktree", "add", "-q", worktree, "feature")
        defer { try? FileManager.default.removeItem(atPath: worktree) }
        try setup.local.git("branch", "-q", "loose")
        let repository = setup.local.worktree.repository

        let main = try await repository.worktree(checkingOut: .localBranch("main"))
        let feature = try await repository.worktree(checkingOut: .localBranch("feature"))
        XCTAssertEqual(main.map { URL(fileURLWithPath: $0.path.string).resolvingSymlinksInPath().path }, URL(fileURLWithPath: setup.local.path).resolvingSymlinksInPath().path)
        XCTAssertEqual(feature.map { URL(fileURLWithPath: $0.path.string).resolvingSymlinksInPath().path }, URL(fileURLWithPath: worktree).resolvingSymlinksInPath().path)
        let loose = try await repository.worktree(checkingOut: .localBranch("loose"))
        XCTAssertNil(loose)
    }

    func testResetToUpstreamDropsLocalCommitsOnlyWhenTheBranchHasNotMoved() async throws {
        let setup = try makeSetup()
        defer { setup.remove() }
        let theirs = try setup.advanceRemoteFeature()
        try setup.local.git("switch", "-q", "feature")
        let mine = try setup.local.commit("mine", file: "mine.txt")
        try setup.local.git("switch", "-q", "main")
        _ = try await setup.local.worktree.repository.fastForwardToUpstream(.localBranch("feature"))

        do {
            try await setup.local.worktree.repository.updateBranch(.localBranch("feature"), to: "feature@{upstream}", expecting: theirs)
            XCTFail("a stale expected position must refuse the reset")
        } catch is GitError {}
        XCTAssertEqual(try setup.local.objectName("refs/heads/feature"), mine)

        try await setup.local.worktree.repository.updateBranch(.localBranch("feature"), to: "feature@{upstream}", expecting: mine)
        XCTAssertEqual(try setup.local.objectName("refs/heads/feature"), theirs)
    }
}

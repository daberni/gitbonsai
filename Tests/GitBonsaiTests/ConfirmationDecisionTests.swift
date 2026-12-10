import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// The questions use cases ask before they lose work, answered in code: each button leads to its own git outcome in a real repository, and Cancel changes nothing.
@MainActor
final class ConfirmationDecisionTests: XCTestCase {
    private var fixture: RepositoryFixture!
    private var tab: TabFixture!

    override func setUp() async throws {
        fixture = try RepositoryFixture()
        tab = TabFixture(fixture.repo)
        try await tab.load()
        staging = StagingUseCase(context: tab.context.repositoryContext)
        staging.delegate = tab.controller
    }

    override func tearDown() async throws {
        tab.context.lifecycle.close()
        fixture.remove()
    }

    private var repo: FixtureRepo { fixture.repo }
    private var staging: StagingUseCase!

    /// A commit on `parent` that no branch holds, standing in for one that arrived on the remote.
    private func remoteCommit(on parent: String, _ message: String) throws -> ObjectName {
        ObjectName(try repo.git("commit-tree", "\(parent)^{tree}", "-p", parent, "-m", message))
    }

    /// Waits for what the answer leads to; unlike `waitUntil`, never reaching it fails, since a wrong button mapping shows exactly that way.
    private func expect(file: StaticString = #filePath, line: UInt = #line, _ condition: @MainActor () -> Bool) async {
        do { try await waitUntil(condition) } catch { XCTFail("condition not reached in time", file: file, line: line) }
    }

    /// Lets an answered action run what it started; nothing it runs may happen after this.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(500)) }

    // MARK: Pull of a branch that has diverged

    /// feature, checked out nowhere, has a commit of its own and origin's feature one the local branch lacks; the pull fetches it.
    private func divergeFeature() async throws -> (local: ObjectName, remote: ObjectName) {
        let origin = fixture.origin
        let remote = ObjectName(try origin.git("commit-tree", "feature^{tree}", "-p", "feature", "-m", "remote f2"))
        try origin.git("update-ref", "refs/heads/feature", remote)
        try repo.git("switch", "-q", "feature")
        let local = try repo.commit("local f2", file: "local.txt")
        try repo.git("switch", "-q", "main")
        try await tab.load()
        return (local, remote)
    }

    func testPullOfADivergedBranchResetsItToItsUpstreamOnReset() async throws {
        let (_, remote) = try await divergeFeature()
        tab.prompter.replies = [.button("Reset to origin/feature")]
        let menu = tab.controller.sidebarMenu(for: .branch(try tab.ref("feature")))
        try XCTUnwrap(menu.entry("Pull feature")).run()
        await expect { (try? self.repo.objectName("feature")) == remote }
        XCTAssertEqual(tab.prompter.asked, ["Branch and Upstream have diverged"])
        XCTAssertEqual(tab.prompter.lastButtons, ["Checkout and Pull…", "Reset to origin/feature", "Cancel"])
        XCTAssertEqual(tab.prompter.reports, [])
    }

    func testPullOfADivergedBranchKeepsItOnCancel() async throws {
        let (local, _) = try await divergeFeature()
        let menu = tab.controller.sidebarMenu(for: .branch(try tab.ref("feature")))
        try XCTUnwrap(menu.entry("Pull feature")).run()
        await expect { !self.tab.prompter.asked.isEmpty }
        try await settle()
        XCTAssertEqual(tab.prompter.asked, ["Branch and Upstream have diverged"])
        XCTAssertEqual(try repo.objectName("feature"), local)
        XCTAssertEqual(try repo.git("rev-parse", "--abbrev-ref", "HEAD"), "main")
    }

    func testPullOfADivergedBranchChecksItOutOnCheckoutAndPull() async throws {
        _ = try await divergeFeature()
        tab.prompter.replies = [.button("Checkout and Pull…")]
        let menu = tab.controller.sidebarMenu(for: .branch(try tab.ref("feature")))
        try XCTUnwrap(menu.entry("Pull feature")).run()
        await expect { (try? self.repo.git("rev-parse", "--abbrev-ref", "HEAD")) == "feature" }
        XCTAssertEqual(tab.prompter.asked.first, "Branch and Upstream have diverged")
    }

    // MARK: Push that the remote rejects

    /// feature and origin's feature each have a commit the other lacks, and the remote one is fetched, so the lease of a forced push holds.
    private func pushDivergedFeature() async throws -> (local: ObjectName, remote: ObjectName) {
        let commits = try await divergeFeature()
        try repo.git("fetch", "-q", "origin")
        try await tab.load()
        tab.push.push(.branch(try tab.ref("feature"), remote: Remote("origin"), remoteBranch: "refs/heads/feature", setUpstream: false, forceWithLease: false), upstream: try tab.ref("origin/feature"))
        return commits
    }

    func testRejectedPushOverwritesTheRemoteBranchOnForce() async throws {
        tab.prompter.replies = [.button("Overwrite with --force-with-lease")]
        let (local, _) = try await pushDivergedFeature()
        await expect { (try? self.fixture.origin.objectName("feature")) == local }
        XCTAssertEqual(tab.prompter.reports, ["Push rejected"])
        // Pulling first is on offer only for the checked-out branch.
        XCTAssertEqual(tab.prompter.lastButtons, ["Overwrite with --force-with-lease"])
    }

    func testStaleForcePushFetchesRemoteTipWithoutOverwritingIt() async throws {
        let (local, remote) = try await divergeFeature()
        let branch = try tab.ref("feature")
        let upstream = try XCTUnwrap(tab.model.state.snapshot.refs.branch(branch)?.upstream)
        XCTAssertNotEqual(try repo.objectName("origin/feature"), remote)
        tab.prompter.replies = [.button("Overwrite with --force-with-lease")]

        tab.push.push(branch, to: upstream)

        await expect { self.tab.prompter.reports.contains("Force push rejected") }
        XCTAssertEqual(try repo.objectName("origin/feature"), remote)
        XCTAssertNotNil(tab.model.state.history.rowIndex(of: remote))
        XCTAssertEqual(try fixture.origin.objectName("feature"), remote)
        XCTAssertEqual(try repo.objectName("feature"), local)
    }

    func testRejectedPushDuringMergeOmitsPullAndPushAgain() async throws {
        _ = try await divergeFeature()
        try repo.git("switch", "-q", "feature")
        try repo.git("merge", "--no-commit", "--no-ff", "main")
        await tab.model.loader.refresh()
        XCTAssertEqual(tab.controller.commandState.operation, .merge)
        tab.push.pushCurrent()
        await expect { self.tab.prompter.reports == ["Push rejected"] }
        XCTAssertEqual(tab.prompter.lastButtons, ["Overwrite with --force-with-lease"])
    }

    func testRejectedPushLeavesTheRemoteBranchWhenDismissed() async throws {
        let (_, remote) = try await pushDivergedFeature()
        await expect { self.tab.prompter.reports == ["Push rejected"] }
        try await settle()
        XCTAssertEqual(try fixture.origin.objectName("feature"), remote)
    }

    // MARK: Bringing a checked-out branch up to its remote branch

    /// main has a commit of its own and origin/main one main lacks.
    private func divergeMain() async throws -> (local: ObjectName, remote: ObjectName) {
        let remote = try remoteCommit(on: "main", "remote c4")
        let local = try repo.commit("local c4", file: "local.txt")
        try repo.git("update-ref", "refs/remotes/origin/main", remote)
        try await tab.load()
        return (local, remote)
    }

    func testUpstreamUpdateDropsOwnCommitsOnReset() async throws {
        let (_, remote) = try await divergeMain()
        tab.prompter.replies = [.button("Reset to origin/main, drop 1 Commit")]
        await tab.checkout.upstreamUpdate.update(try tab.ref("main"), to: try tab.ref("origin/main"), worktreePath: nil)
        XCTAssertEqual(try repo.objectName("main"), remote)
        XCTAssertEqual(tab.prompter.asked, ["main has 1 Commit of its own"])
        XCTAssertEqual(tab.prompter.reports, [])
    }

    func testUpstreamUpdateKeepsOwnCommitsOnCancel() async throws {
        let (local, _) = try await divergeMain()
        await tab.checkout.upstreamUpdate.update(try tab.ref("main"), to: try tab.ref("origin/main"), worktreePath: nil)
        XCTAssertEqual(try repo.objectName("main"), local)
        XCTAssertEqual(tab.prompter.asked.count, 1)
    }

    func testUpstreamUpdateJoinsOnTheJoinButton() async throws {
        let (local, remote) = try await divergeMain()
        try repo.git("config", "pull.rebase", "false")
        await tab.model.loader.refresh()
        tab.prompter.replies = [.button("Merge origin/main")]
        await tab.checkout.upstreamUpdate.update(try tab.ref("main"), to: try tab.ref("origin/main"), worktreePath: nil)
        let parents = try repo.git("rev-list", "--parents", "-n", "1", "main").split(separator: " ").dropFirst().map { ObjectName(String($0)) }
        XCTAssertEqual(Set(parents), [local, remote], "a merge of both")
    }

    // MARK: Hard reset

    func testCleanHardResetAsksBeforeLeavingThePreviousTipWithoutARef() async throws {
        let previous = try repo.commit("local only", file: "local.txt")
        try repo.git("update-ref", "refs/test-backup/internal", previous)
        await tab.model.loader.refresh()
        let branch = try tab.ref("main")
        let loaded = await tab.model.state.worktree.repository.readCommit("HEAD^")
        let target = try XCTUnwrap(loaded)
        let reset = ResetUseCase(context: tab.context.repositoryContext)
        reset.delegate = tab.controller
        reset.reset(branch, to: target, mode: .hard)

        await expect { !self.tab.prompter.asked.isEmpty || (try? self.repo.objectName("HEAD")) != previous }
        XCTAssertEqual(tab.prompter.asked, ["Reset Branch and lose Commits?"])
        XCTAssertEqual(try repo.objectName("HEAD"), previous, "Cancel leaves the previous tip in place")
    }

    func testCleanHardResetWithPreviousTipKeptByAnotherRefRunsWithoutConfirmation() async throws {
        let previous = try repo.commit("local commit", file: "local.txt")
        await tab.model.loader.refresh()
        let branch = try tab.ref("main")
        let loaded = await tab.model.state.worktree.repository.readCommit("HEAD^")
        let target = try XCTUnwrap(loaded)
        // The confirmation decision must see a ref created after the last tab snapshot.
        try repo.git("tag", "keep-tip", previous)
        let reset = ResetUseCase(context: tab.context.repositoryContext)
        reset.delegate = tab.controller
        reset.reset(branch, to: target, mode: .hard)

        await expect { (try? self.repo.objectName("HEAD")) == target.id }
        XCTAssertEqual(tab.prompter.asked, [])
        XCTAssertEqual(try repo.objectName("keep-tip"), previous)
    }

    func testCleanHardResetWithPreviousTipKeptByDetachedWorktreeRunsWithoutConfirmation() async throws {
        let previous = try repo.commit("local commit", file: "local.txt")
        let linked = repo.url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: linked) }
        try repo.git("worktree", "add", "--detach", linked.path, previous)
        await tab.model.loader.refresh()
        let branch = try tab.ref("main")
        let loaded = await tab.model.state.worktree.repository.readCommit("HEAD^")
        let target = try XCTUnwrap(loaded)
        let reset = ResetUseCase(context: tab.context.repositoryContext)
        reset.delegate = tab.controller
        reset.reset(branch, to: target, mode: .hard)

        await expect { (try? self.repo.objectName("HEAD")) == target.id }
        XCTAssertEqual(tab.prompter.asked, [])
        XCTAssertEqual(try repo.git("-C", linked.path, "rev-parse", "HEAD"), previous.rawValue)
    }

    // MARK: Discarding all changes

    /// An edit to a tracked file and an untracked file.
    private func makeChanges() async throws -> (tracked: URL, untracked: URL) {
        try repo.write("two.txt", "edited\n")
        try repo.write("new.txt", "new\n")
        await tab.model.loader.refresh()
        return (repo.url.appendingPathComponent("two.txt"), repo.url.appendingPathComponent("new.txt"))
    }

    func testDiscardOnlyUntrackedFilesRequiresJustRemovalConfirmation() async throws {
        try repo.write("one-new.txt", "one")
        try repo.write("two-new.txt", "two")
        await tab.model.loader.refresh()
        tab.prompter.replies = [.cancel, .button("Remove")]
        staging.discardAll(.everything)
        await expect { !self.tab.prompter.asked.isEmpty }
        XCTAssertEqual(tab.prompter.asked, ["Remove 2 untracked files?"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo.url.appendingPathComponent("one-new.txt").path))
        staging.discardAll(.everything)
        await expect { (try? self.repo.git("status", "--porcelain")) == "" }
    }

    func testDiscardAllKeepsUntrackedFilesWithTheOptionOff() async throws {
        let (_, untracked) = try await makeChanges()
        tab.prompter.replies = [.button("Discard", checkingOption: false)]
        staging.discardAll(.unstaged)
        await expect { (try? self.repo.git("status", "--porcelain", "--", "two.txt")) == "" }
        try await settle()
        XCTAssertTrue(FileManager.default.fileExists(atPath: untracked.path))
        XCTAssertEqual(tab.prompter.asked, ["Discard all unstaged Changes?"])
    }

    func testDiscardAllMovesUntrackedFilesToTheTrashWithTheOptionOn() async throws {
        let (_, untracked) = try await makeChanges()
        tab.prompter.replies = [.button("Discard", checkingOption: true)]
        staging.discardAll(.unstaged)
        await expect { !FileManager.default.fileExists(atPath: untracked.path) }
        XCTAssertEqual(try repo.git("status", "--porcelain", "--", "two.txt"), "")
    }

    func testDiscardAllChangesNothingOnCancel() async throws {
        let (tracked, untracked) = try await makeChanges()
        staging.discardAll(.unstaged)
        await expect { !self.tab.prompter.asked.isEmpty }
        try await settle()
        XCTAssertEqual(try String(contentsOf: tracked, encoding: .utf8), "edited\n")
        XCTAssertTrue(FileManager.default.fileExists(atPath: untracked.path))
    }
}

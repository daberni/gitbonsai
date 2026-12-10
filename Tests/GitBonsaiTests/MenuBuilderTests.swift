import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// The context menus as data: which entries each subject offers where, in the approved group order (go there | sync | integrate | remove | create | change | copy), and why an entry is disabled.
@MainActor
final class MenuBuilderTests: XCTestCase {
    private var fixture: RepositoryFixture!
    private var tab: TabFixture!

    override func setUp() async throws {
        fixture = try RepositoryFixture()
        tab = TabFixture(fixture.repo)
        try await tab.load()
    }

    override func tearDown() async throws {
        tab.context.lifecycle.close()
        fixture.remove()
    }

    private func short(_ sha: ObjectName) -> String { String(sha.rawValue.prefix(7)) }

    func testSidebarBranchMenuFollowsTheGroupOrder() throws {
        let menu = tab.controller.sidebarMenu(for: .branch(try tab.ref("feature")))
        XCTAssertEqual(menu.outline, [
            ["Checkout feature"],
            ["Pull feature", "Push feature"],
            ["Merge feature into main", "Rebase main onto feature"],
            ["Delete feature…", "Delete Branches…"],
            ["Create Branch…", "Create Worktree…", "Create Tag…", "Create annotated Tag…"],
            ["Rename…", "Change Upstream…"],
            ["Copy feature", "Copy \(short(fixture.feature))"],
        ])
    }

    /// Checking out, merging, rebasing onto or deleting the branch HEAD is on would act on itself.
    func testCheckedOutBranchOffersOnlyWhatDoesNotActOnItself() throws {
        let menu = tab.controller.sidebarMenu(for: .branch(try tab.ref("main")))
        XCTAssertEqual(menu.outline, [
            ["Pull main", "Push main"],
            ["Create Branch…", "Create Tag…", "Create annotated Tag…"],
            ["Rename…", "Change Upstream…"],
            ["Copy main", "Copy \(short(fixture.head))"],
        ])
    }

    /// A branch checked out in another worktree is reached by switching the tab there, and only goes together with that worktree.
    func testBranchOfAnotherWorktreeSwitchesThereInsteadOfCheckingOut() throws {
        let menu = tab.controller.sidebarMenu(for: .branch(try tab.ref("other")))
        XCTAssertEqual(menu.outline.first, ["Switch to Worktree wt"])
        XCTAssertNil(menu.entry("Create Worktree…"), "a branch with a worktree gets no second one")
        XCTAssertNil(menu.entry("Pull other"), "no upstream, nothing to pull")
    }

    /// On a pill the commit section offers Copy SHA, Create Worktree… and the rebase onto the commit, so the branch's section leaves them out.
    func testPillMenuZipsTheBranchWithItsCommitWithoutDuplicates() throws {
        let menu = tab.controller.pillMenu(for: fixture.feature, ref: .branch("feature"))
        let titles = menu.joined().map(\.plainTitle)
        XCTAssertEqual(titles.filter { $0 == "Copy \(short(fixture.feature))" }.count, 1)
        XCTAssertEqual(titles.filter { $0 == "Create Worktree…" }.count, 1)
        XCTAssertEqual(titles.filter { $0 == "Pull feature" }.count, 1)
        XCTAssertEqual(titles.filter { $0 == "Push feature" }.count, 1)
        XCTAssertEqual(menu.outline.first, ["Checkout feature", "Checkout Commit \(short(fixture.feature)) (Detached HEAD)"])
        XCTAssertEqual(menu.outline.last, ["Copy feature", "Copy \(short(fixture.feature))", "Save Patch…"])
        XCTAssertFalse(menu.joined().contains { $0.plainTitle == "origin/feature" }, "the remote branch beside its local branch adds no submenu of its own")
        XCTAssertEqual(titles.filter { $0 == "Rebase main onto feature" }.count, 1)
    }

    /// The row menu of a commit with one branch pill equals that pill's menu; with several branch pills each leads as a submenu.
    func testRowMenuLeadsWithASubmenuPerBranchWhenSeveralSitOnTheCommit() throws {
        XCTAssertEqual(tab.controller.rowMenu(for: fixture.feature).outline, tab.controller.pillMenu(for: fixture.feature, ref: .branch("feature")).outline)
        let leading = try XCTUnwrap(tab.controller.rowMenu(for: fixture.head).first)
        XCTAssertEqual(leading.map(\.plainTitle), ["main", "other"])
        XCTAssertNotNil(leading[1].submenu?.entry("Switch to Worktree wt"))
    }

    /// Stash menus follow the shared group order, the same in the Stashes list and on the history's stash row.
    func testStashMenusFollowTheGroupOrder() throws {
        let stash = try XCTUnwrap(tab.model.state.snapshot.stashes.first).commitID
        let expected = [["Show Diff"], ["Apply Stash", "Pop Stash"], ["Drop Stash…"], ["Create Branch…"], ["Copy \(short(stash))"]]
        XCTAssertEqual(tab.controller.stashMenu(stash).outline, expected)
        XCTAssertEqual(tab.controller.rowMenu(for: stash).outline, expected)
    }

    /// The Tags list leads with the jump and checks out detached; on a pill the commit's own checkout covers that. origin lacks the tag, so it is offered a push and no delete.
    func testTagMenusDifferBetweenListAndPill() async throws {
        try await waitUntil { !self.tab.isAskingRemoteTags && self.tab.remoteTagDeletions(.tag("v1")).isEmpty }
        let list = tab.controller.tagMenu(.tag("v1"))
        XCTAssertEqual(list.outline, [["Jump to Commit", "Checkout (Detached HEAD)"], ["Push v1 to origin"], ["Delete v1"], ["Copy Tag"]])
        let pill = tab.controller.pillMenu(for: fixture.tagged, ref: .tag("v1"))
        XCTAssertNil(pill.entry("Checkout (Detached HEAD)"))
        XCTAssertNotNil(pill.entry("Checkout Commit \(short(fixture.tagged)) (Detached HEAD)"))
        XCTAssertEqual(pill.outline.last, ["Copy Tag", "Copy \(short(fixture.tagged))", "Save Patch…"])
    }

    func testRemoteTagAnswersAreReadAgainstTheNewSnapshotWithThePanelClosed() async throws {
        let name = Ref.tag("v1")
        try await tab.model.state.repository.push(.tags(remote: "origin"))
        await tab.model.loader.reloadRemoteTags()
        try await waitUntil { !self.tab.isAskingRemoteTags }
        XCTAssertFalse(tab.controller.tagPanel.isShown)
        XCTAssertEqual(tab.remoteTagDeletions(name).first?.isChecked, true)
        XCTAssertNotNil(tab.model.state.snapshot.refs.tag(name))
        XCTAssertNil(tab.controller.tagMenu(name).entry("Fetch from origin"))

        try fixture.repo.git("tag", "-d", "v1")
        await tab.model.loader.refresh()

        XCTAssertNil(tab.model.state.snapshot.refs.tag(name))
        XCTAssertEqual(TagRules.remotesOnlyHaving(tab.model.state.remoteStates(ofTag: name)), ["origin"])
        XCTAssertNotNil(tab.controller.tagMenu(name).entry("Fetch from origin"))
    }

    /// A tag can move on the remote after the panel loaded. Only an actual rejection may offer to replace it.
    func testPushingChangedRemoteTagWaitsForConfirmation() async throws {
        try await waitUntil { !self.tab.isAskingRemoteTags }
        try fixture.origin.git("tag", "v1", fixture.head)
        tab.prompter.replies = [.cancel, .confirm]
        let push = try XCTUnwrap(tab.controller.tagMenu(.tag("v1")).entry("Push v1 to origin"))
        push.run()
        try await waitUntil { !self.tab.prompter.asked.isEmpty || !self.tab.prompter.reports.isEmpty }
        XCTAssertEqual(tab.prompter.asked, ["Replace Tag on Remote?"])
        XCTAssertEqual(try fixture.origin.objectName("refs/tags/v1"), fixture.head)

        let footer = try XCTUnwrap(tab.controller.tagPanel.list.actions.first { $0.title == "Push Tag" })
        footer.perform("v1", NSView())
        try await waitUntil { self.tab.prompter.asked.count == 2 || !self.tab.prompter.reports.isEmpty }
        XCTAssertEqual(tab.prompter.asked.count, 2)
        guard tab.prompter.asked.count == 2 else { return }
        try await waitUntil { (try? self.fixture.origin.objectName("refs/tags/v1")) == self.fixture.tagged }
    }

    func testRebaseBlocksPanelCheckoutAndStashWrites() throws {
        let operation = OperationProgress(kind: .rebase, step: nil, total: nil, branch: nil, onto: nil, commit: nil)
        tab.model.loader.apply(tab.model.state.snapshot, status: tab.model.state.status, operationProgress: operation)
        let tag = try XCTUnwrap(tab.controller.tagPanel.list.actions.first { $0.title.hasPrefix("Checkout") })
        XCTAssertFalse(tag.isEnabled("v1"))
        let stash = try XCTUnwrap(tab.model.state.snapshot.stashes.first)
        for title in ["Apply Stash", "Pop Stash"] {
            let action = try XCTUnwrap(tab.controller.stashPanel.list.actions.first { $0.title == title })
            XCTAssertFalse(action.isEnabled(stash.commitID.rawValue), title)
        }
        let pop = try XCTUnwrap(tab.controller.allCommands().first { $0.id == CommandSpec.pop.id })
        XCTAssertFalse(pop.isEnabled)
    }

    private func pushTagToOrigin() async throws {
        try await waitUntil { !self.tab.isAskingRemoteTags }
        let pushMenu = tab.controller.tagMenu(.tag("v1"))
        try XCTUnwrap(pushMenu.entry("Push v1 to origin")).run()
        // The remote ref can exist before the push has finished and entered the command log used by the tag cache.
        try await waitUntil { self.tab.context.repositoryContext.writes.running == nil && (try? self.fixture.origin.git("tag", "--list", "v1"))?.isEmpty == false }
        await tab.model.loader.reloadRemoteTags()
        try await waitUntil { !self.tab.isAskingRemoteTags && self.tab.remoteTagDeletions(.tag("v1")).first?.isChecked == true }
    }

    /// Once origin has the tag, its one Delete asks and offers origin, checked; confirmed, the tag goes here and on origin.
    func testDeletingATagThatOriginHasOffersOriginAndDeletesItThere() async throws {
        try await pushTagToOrigin()
        XCTAssertEqual(tab.controller.tagMenu(.tag("v1")).outline, [["Jump to Commit", "Checkout (Detached HEAD)"], ["Delete v1…"], ["Copy Tag"]], "origin has the same tag: no push")
        XCTAssertNotNil(tab.controller.pillMenu(for: fixture.tagged, ref: .tag("v1")).entry("Delete v1…"))

        tab.prompter.formReplies = [.confirmWithCheckbox(true)]
        let deleteMenu = tab.controller.tagMenu(.tag("v1"))
        try XCTUnwrap(deleteMenu.entry("Delete v1…")).run()
        try await waitUntil { (try? self.fixture.origin.git("tag", "--list", "v1"))?.isEmpty == true }

        XCTAssertEqual(tab.prompter.asked.last, "Delete Tag?")
        XCTAssertEqual(try fixture.repo.git("tag", "--list", "v1"), "")
        XCTAssertEqual(try fixture.origin.git("tag", "--list", "v1"), "")
    }

    /// A tag whose commit no branch reaches asks first, as a branch does, also without a remote; cancelled it stays, confirmed it goes.
    func testDeletingATagOnCommitsNoBranchReachesAsksFirst() async throws {
        try fixture.repo.git("switch", "-q", "--detach", fixture.root)
        let lost = try fixture.repo.commit("lost", file: "lost.txt")
        try fixture.repo.git("tag", "lost", lost)
        try fixture.repo.git("switch", "-q", "main")
        try await waitUntil { !self.tab.isAskingRemoteTags }

        await tab.model.loader.refresh()
        let menu = tab.controller.tagMenu(.tag("lost"))
        let delete = try XCTUnwrap(menu.entry("Delete lost…"))
        delete.run()
        try await waitUntil { self.tab.prompter.asked.last == "Delete Tag?" }
        XCTAssertEqual(try fixture.repo.git("tag", "--list", "lost").trimmingCharacters(in: .whitespacesAndNewlines), "lost", "cancelled, the tag stays")

        tab.prompter.formReplies = [.confirm]
        delete.run()
        try await waitUntil { (try? self.fixture.repo.git("tag", "--list", "lost"))?.isEmpty == true }
        XCTAssertEqual(try fixture.repo.git("tag", "--list", "lost"), "")
    }

    /// A tag that a branch reaches and no remote has goes without a question.
    func testDeletingAMergedTagWithoutRemoteCopyDoesNotAsk() async throws {
        try await waitUntil { !self.tab.isAskingRemoteTags && self.tab.remoteTagDeletions(.tag("v1")).isEmpty }
        let deleteMenu = tab.controller.tagMenu(.tag("v1"))
        try XCTUnwrap(deleteMenu.entry("Delete v1")).run()
        try await waitUntil { (try? self.fixture.repo.git("tag", "--list", "v1"))?.isEmpty == true }
        XCTAssertFalse(tab.prompter.asked.contains("Delete Tag?"))
    }

    /// Left unchecked, origin keeps the tag; only the local one goes.
    func testDeletingATagWithOriginUncheckedKeepsItThere() async throws {
        try await pushTagToOrigin()

        tab.prompter.formReplies = [.confirmWithCheckbox(false)]
        let deleteMenu = tab.controller.tagMenu(.tag("v1"))
        try XCTUnwrap(deleteMenu.entry("Delete v1…")).run()
        try await waitUntil { (try? self.fixture.repo.git("tag", "--list", "v1"))?.isEmpty == true }

        XCTAssertEqual(try fixture.repo.git("tag", "--list", "v1"), "")
        XCTAssertEqual(try fixture.origin.git("tag", "--list", "v1").trimmingCharacters(in: .whitespacesAndNewlines), "v1")
    }

    /// Moves of a commit say why they cannot run instead of disappearing.
    func testRewriteEntriesSayWhyTheyAreDisabled() throws {
        let head = tab.controller.rowMenu(for: fixture.head)
        XCTAssertEqual(head.entry("Move up")?.disabledReason, "Already the topmost commit")
        XCTAssertTrue(head.entry("Move down")?.isEnabled ?? false)
        let root = tab.controller.rowMenu(for: fixture.root)
        XCTAssertEqual(root.entry("Drop Commit")?.disabledReason, "The repository’s first commit has no parent")
        XCTAssertEqual(root.entry("Move down")?.disabledReason, "The repository’s first commit has no parent")
    }

    /// The worktree the tab shows cannot be switched to, and its Remove says why it is disabled; the main worktree cannot be locked or removed.
    func testWorktreeMenusProtectTheShownAndTheMainWorktree() throws {
        let main = try XCTUnwrap(tab.model.state.snapshot.worktrees.first { $0.worktree.isMain })
        let other = try XCTUnwrap(tab.model.state.snapshot.worktrees.first { !$0.worktree.isMain })
        XCTAssertEqual(tab.controller.sidebarMenu(for: .worktree(main, isCurrent: true)).outline, [["Show in Finder", "Open in Terminal"], ["Copy Path"]])
        XCTAssertEqual(tab.controller.sidebarMenu(for: .worktree(other, isCurrent: false)).outline, [["Switch to Worktree wt", "Show in Finder", "Open in Terminal"], ["Remove…"], ["Lock…"], ["Copy Path"]])
        XCTAssertEqual(tab.controller.sidebarMenu(for: .worktree(other, isCurrent: true)).outline, [["Show in Finder", "Open in Terminal"], ["Remove… (Currently open)"], ["Lock…"], ["Copy Path"]])
    }

    /// A branch checked out in another worktree leads with that worktree's menu, which can remove it; the branch's own section switches there, so the submenu does not.
    func testPillOfABranchInAnotherWorktreeLeadsWithTheWorktreeMenu() throws {
        let menu = tab.controller.pillMenu(for: fixture.head, ref: .branch("other"))
        let leading = try XCTUnwrap(menu.first?.first)
        XCTAssertEqual(leading.plainTitle, "wt")
        XCTAssertEqual(leading.submenu?.outline, [["Show in Finder", "Open in Terminal"], ["Remove…"], ["Lock…"], ["Copy Path"]])
        XCTAssertNotNil(menu.entry("Switch to Worktree wt"))
        XCTAssertNotNil(menu.entry("Copy \(short(fixture.head))"), "the commit section follows")
    }

    /// Another worktree's detached HEAD has a pill of its own: the worktree's menu zipped with the commit section, the worktree's entries first in each group.
    func testDetachedWorktreePillZipsTheWorktreeWithItsCommit() async throws {
        let path = fixture.repo.url.deletingLastPathComponent().appendingPathComponent("detached").path
        try fixture.repo.git("worktree", "add", "-q", "--detach", path, fixture.tagged)
        await tab.model.loader.refresh()
        let listed = try XCTUnwrap(tab.model.state.snapshot.worktrees.first { $0.worktree.path.lastComponent?.string == "detached" }).worktree.path
        let menu = tab.controller.pillMenu(for: fixture.tagged, ref: .worktree(listed))
        XCTAssertEqual(Array(menu.outline.first?.prefix(3) ?? []), ["Switch to Worktree detached", "Show in Finder", "Open in Terminal"])
        let removeGroup = try XCTUnwrap(menu.outline.first { $0.contains("Remove Worktree…") })
        XCTAssertEqual(removeGroup.first, "Remove Worktree…")
        XCTAssertTrue(menu.entry("Remove Worktree…")?.isEnabled ?? false)
        XCTAssertNotNil(menu.entry("Lock…"))
        XCTAssertNotNil(menu.entry("Copy Path"))
        XCTAssertEqual(menu.outline.last?.contains("Copy \(short(fixture.tagged))"), true)
        XCTAssertEqual(menu.joined().filter { $0.plainTitle.hasPrefix("Switch to") }.count, 1)
    }

    /// A worktree whose folder is gone offers only removing git's record of it.
    func testMissingWorktreeOffersOnlyRemove() async throws {
        try FileManager.default.removeItem(atPath: fixture.worktreePath)
        await tab.model.loader.refresh()
        let missing = try XCTUnwrap(tab.model.state.snapshot.worktrees.first { !$0.worktree.isMain })
        XCTAssertTrue(missing.worktree.isPrunable)
        XCTAssertEqual(tab.controller.sidebarMenu(for: .worktree(missing, isCurrent: false)).outline, [["Remove"]])
    }

    /// While git is in the middle of an operation, entries that move HEAD or rewrite history say so; copying, creating and pushing stay.
    func testEntriesThatMoveHeadWaitWhileAnOperationRuns() throws {
        let rebase = OperationProgress(kind: .rebase, step: nil, total: nil, branch: nil, onto: nil, commit: nil)
        tab.model.loader.apply(tab.model.state.snapshot, status: tab.model.state.status, operationProgress: rebase)
        let branch = tab.controller.sidebarMenu(for: .branch(try tab.ref("feature")))
        for title in ["Checkout feature", "Pull feature", "Merge feature into main", "Rebase main onto feature"] {
            XCTAssertEqual(branch.entry(title)?.disabledReason, "Rebase in progress", title)
        }
        for title in ["Push feature", "Create Branch…", "Copy feature", "Rename…"] {
            XCTAssertEqual(branch.entry(title)?.isEnabled, true, title)
        }
        let linked = try XCTUnwrap(tab.model.state.snapshot.worktrees.first { !$0.worktree.isMain })
        let worktreeMenu = tab.controller.sidebarMenu(for: .worktree(linked, isCurrent: false))
        XCTAssertEqual(worktreeMenu.entry("Switch to Worktree wt")?.isEnabled, true)
        let linkedBranchMenu = tab.controller.sidebarMenu(for: .branch(try tab.ref("other")))
        XCTAssertEqual(linkedBranchMenu.entry("Switch to Worktree wt")?.isEnabled, true)
        let row = tab.controller.rowMenu(for: fixture.tagged)
        XCTAssertEqual(row.entry("Reset main to here")?.disabledReason, "Rebase in progress")
        XCTAssertEqual(row.entry("Revert Commit")?.disabledReason, "Rebase in progress")
        XCTAssertEqual(row.entry("Edit Commit Message")?.disabledReason, "Rebase in progress")
        XCTAssertEqual(row.entry("Create Tag…")?.isEnabled, true)
    }

    func testRemoteCheckoutFromBranchMenuFastForwardsTrackingBranch() async throws {
        try fixture.repo.git("branch", "-f", "feature", fixture.root)
        await tab.model.loader.refresh()
        let menu = tab.controller.sidebarMenu(for: .branch(try tab.ref("origin/feature")))
        try XCTUnwrap(menu.entry("Checkout feature")).run()
        try await waitUntil { self.tab.model.state.currentBranch == .localBranch("feature") }
        XCTAssertEqual(try fixture.repo.objectName("HEAD"), fixture.feature)
    }

    /// A remote branch checks out the local branch of its name, offers Merge and Rebase like a local one, and deletes under its own name.
    func testRemoteBranchMenuChecksOutTheLocalBranchAndIntegrates() throws {
        let menu = tab.controller.sidebarMenu(for: .branch(try tab.ref("origin/feature")))
        XCTAssertEqual(menu.outline.first, ["Checkout feature"])
        XCTAssertEqual(menu.outline[1], ["Pull feature"])
        XCTAssertNotNil(menu.entry("Merge origin/feature into main"))
        XCTAssertNotNil(menu.entry("Rebase main onto origin/feature"))
        XCTAssertNotNil(menu.entry("Delete origin/feature…"))
    }

    /// A branch whose tip HEAD already contains has nothing to merge or rebase onto, and deleting it asks nothing, so it has no ellipsis.
    func testBranchContainedInHeadOffersNoMergeOrRebase() async throws {
        try fixture.repo.git("branch", "old", fixture.tagged)
        await tab.model.loader.refresh()
        let menu = tab.controller.sidebarMenu(for: .branch(try tab.ref("old")))
        XCTAssertNil(menu.entry("Merge old into main"))
        XCTAssertNil(menu.entry("Rebase main onto old"))
        XCTAssertNotNil(menu.entry("Delete old"))
    }

    /// "Delete Branches…" needs a remote branch to delete; a configured upstream that was deleted on the remote and pruned does not count.
    func testDeleteBranchesNeedsAnExistingRemoteBranch() async throws {
        XCTAssertNotNil(tab.controller.sidebarMenu(for: .branch(try tab.ref("feature"))).entry("Delete Branches…"))
        try fixture.origin.git("branch", "-D", "feature")
        try fixture.repo.git("fetch", "-q", "--prune", "origin")
        await tab.model.loader.refresh()
        let feature = try tab.ref("feature")
        XCTAssertEqual(tab.model.state.snapshot.refs.branch(feature)?.upstream?.trackingBranch, .remoteBranch("feature", on: "origin"), "the upstream stays configured")
        XCTAssertNil(tab.controller.sidebarMenu(for: .branch(feature)).entry("Delete Branches…"))
    }

    func testDeletionKeptByAnotherLocalBranchRunsWithoutAQuestion() async throws {
        try fixture.repo.git("switch", "-q", "-c", "survivor", "feature")
        _ = try fixture.repo.commit("keep the feature history", file: "kept.txt")
        try fixture.repo.git("tag", "feature-tip", fixture.feature)
        try fixture.repo.git("switch", "-q", "main")
        await tab.model.loader.refresh()
        try await waitUntil { !self.tab.isAskingRemoteTags }

        let branch = tab.controller.sidebarMenu(for: .branch(.localBranch("feature"))).entry("Delete feature")
        let tag = tab.controller.tagMenu(.tag("feature-tip")).entry("Delete feature-tip")
        XCTAssertNotNil(branch)
        XCTAssertNotNil(tag)
        guard let branch, let tag else { return }
        tag.run()
        try await waitUntil { (try? self.fixture.repo.git("tag", "--list", "feature-tip"))?.isEmpty == true }
        branch.run()
        try await waitUntil { (try? self.fixture.repo.git("branch", "--list", "feature"))?.isEmpty == true }
        XCTAssertTrue(tab.prompter.asked.isEmpty)
    }

    func testDeletingUnmergedBranchFromMenuWaitsForConfirmation() async throws {
        try fixture.repo.git("switch", "-q", "-c", "unmerged")
        let unmerged = try fixture.repo.commit("Only on unmerged", file: "unmerged.txt")
        try fixture.repo.git("switch", "-q", "main")
        await tab.model.loader.refresh()
        let branch = try tab.ref("unmerged")
        let menu = tab.controller.sidebarMenu(for: .branch(branch))
        let entry = try XCTUnwrap(menu.entry("Delete unmerged…"))
        guard case .action(let run) = entry.content else { return XCTFail("Expected a branch deletion action") }

        tab.prompter.replies = [.cancel]
        run()
        try await waitUntil {
            self.tab.prompter.asked.count == 1 || (try? self.fixture.repo.git("branch", "--list", "unmerged"))?.isEmpty == true
        }
        XCTAssertEqual(tab.prompter.asked.last, "Delete Branch?")
        XCTAssertEqual(try fixture.repo.objectName("unmerged"), unmerged)

        tab.prompter.replies = [.confirm]
        run()
        try await waitUntil { (try? self.fixture.repo.git("branch", "--list", "unmerged"))?.isEmpty == true }
        XCTAssertEqual(tab.prompter.asked.count, 2)
        XCTAssertTrue(tab.prompter.reports.isEmpty)
    }

    func testBranchMenuCanRemoveAndRestoreAnUpstream() async throws {
        let branch = try tab.ref("feature")
        let upstream = Ref.remoteBranch("feature", on: "origin")
        XCTAssertEqual(tab.model.state.snapshot.refs.branch(branch)?.upstream?.trackingBranch, upstream)
        let menu = tab.controller.sidebarMenu(for: .branch(branch))
        // A local branch can have the same display name as the chosen remote-tracking ref.
        try fixture.repo.git("branch", upstream.shortName)
        let change = try XCTUnwrap(menu.entry("Change Upstream…"))
        guard case .action(let remove) = change.content else { return XCTFail("Expected an upstream action") }

        tab.prompter.formReplies = [.confirmWithCheckbox(true)]
        remove()
        try await waitUntil {
            guard let branch = self.tab.model.state.snapshot.refs.branch(branch) else { return false }
            return branch.upstream == nil
        }

        let updated = tab.controller.sidebarMenu(for: .branch(branch))
        let set = try XCTUnwrap(updated.entry("Set Upstream…"))
        guard case .action(let restore) = set.content else { return XCTFail("Expected an upstream action") }
        tab.prompter.formReplies = [.confirm]
        restore()
        try await waitUntil { self.tab.model.state.snapshot.refs.branch(branch)?.upstream?.trackingBranch == upstream || !self.tab.prompter.reports.isEmpty }
        XCTAssertEqual(try fixture.repo.git("rev-parse", "--symbolic-full-name", "feature@{upstream}"), upstream.rawValue)
        XCTAssertTrue(tab.prompter.reports.isEmpty)
    }

    func testRemoteMenuRemovesRemoteAndOffersUndo() async throws {
        let menu = tab.controller.sidebarMenu(for: .remote("origin"))
        XCTAssertEqual(menu.outline, [["Fetch origin", "Fetch origin and Prune deleted Branches"], ["Edit Remote…"], ["Remove Remote"]])
        let remove = try XCTUnwrap(menu.entry("Remove Remote"))
        XCTAssertEqual(remove.toolTip, "git remote remove origin")
        remove.run()
        try await waitUntil { self.tab.context.repositoryContext.undoOffer?.operation == "git remote remove origin" }
        XCTAssertFalse(try fixture.repo.git("remote").contains("origin"))
    }
}

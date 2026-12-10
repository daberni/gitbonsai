import GitBonsaiTestSupport
import AppKit
import Darwin
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// The toolbar's split-button menus and the file lists' menu as data. A click on a split button's main part runs the first enabled entry, so which entry that is matters as much as the content.
@MainActor
final class ToolbarAndFileMenuTests: XCTestCase {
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

    private func firstEnabled(_ menu: [[MenuEntry]]) -> String? {
        menu.joined().first { $0.isEnabled }?.plainTitle
    }

    func testFetchMenuOffersEveryRemoteWithAndWithoutPruneAndShowsTheCommands() {
        let menu = tab.fetch.toolbarMenu(tab.controller.commandState)
        XCTAssertEqual(menu.outline, [["Fetch all Remotes"], ["Fetch origin", "Fetch origin and Prune deleted Branches"], ["Fetch Tags from all Remotes"]])
        XCTAssertEqual(menu.joined().map(\.toolTip), ["git fetch --all --prune", "git fetch --no-prune origin", "git fetch --prune origin", "git fetch --all --tags"])
        XCTAssertEqual(firstEnabled(menu), "Fetch all Remotes")
    }

    func testFetchFailureIsReportedOnlyForInteractiveFetch() async throws {
        let missingRemote = fixture.repo.url.appendingPathComponent("missing-remote.git")
        try fixture.repo.git("remote", "set-url", "origin", missingRemote.path)

        let error = await tab.fetch.fetch(.allRemotes, background: true)
        XCTAssertTrue(error is GitError)
        XCTAssertTrue(tab.prompter.reports.isEmpty)

        tab.fetch.run(.allRemotes)
        try await waitUntil { !self.tab.prompter.reports.isEmpty }

        XCTAssertEqual(tab.prompter.reports.count, 1)
        XCTAssertTrue(try XCTUnwrap(tab.prompter.reports.first).hasPrefix("Fetch failed:"))
    }

    func testRunningFetchDisablesEveryFetchVariant() async {
        await tab.model.state.remoteActivity.run(.fetch) {
            let commands = self.tab.fetch.commands(self.tab.controller.commandState)
            let menu = self.tab.fetch.toolbarMenu(self.tab.controller.commandState)
            XCTAssertTrue(menu.joined().allSatisfy { !$0.isEnabled })
            XCTAssertEqual(commands.count, 4)
            XCTAssertTrue(commands.allSatisfy { !$0.isEnabled }, "A single-remote fetch takes the same lock as Fetch all")
        }
    }

    func testConflictStopsPullStashAndCommitAcrossToolbarAndForm() async throws {
        let repo = fixture.repo
        try repo.git("switch", "-q", "-c", "conflicting")
        try repo.commit("side", file: "one.txt", contents: "side\n")
        try repo.git("switch", "-q", "main")
        try repo.commit("main", file: "one.txt", contents: "main\n")
        XCTAssertThrowsError(try repo.git("merge", "conflicting"))
        try repo.write("three.txt", "staged separately\n")
        try repo.git("add", "three.txt")
        await tab.model.loader.refresh()
        let buttons = SheetUI.descendants(of: tab.controller.toolbar).compactMap { $0 as? MenuButton }
        XCTAssertFalse(try XCTUnwrap(buttons.first { $0.title == "Pull" }).isEnabled)
        XCTAssertFalse(try XCTUnwrap(buttons.first { $0.title == "Stash" }).isEnabled)
        let form = tab.controller.commitFormController.view
        form.subjectText = "draft"
        form.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertFalse(try XCTUnwrap(form.subviews.compactMap { $0 as? PrimaryButton }.first).isEnabled)
    }

    func testDetachedHeadOpensPushOptionsWithoutPushingTags() async throws {
        try fixture.repo.git("switch", "-q", "--detach")
        await tab.model.loader.refresh()
        let toolbar = tab.controller.toolbar
        let push = try XCTUnwrap(SheetUI.descendants(of: toolbar).compactMap { $0 as? MenuButton }.first { $0.title == "Push" })
        let options = try XCTUnwrap(toolbar.pushMenu?())
        XCTAssertEqual(options.items.first(where: { $0.isEnabled && !$0.isSeparatorItem })?.plainTitle, "Push Tags to origin")
        let menu = RecordingMenu()
        toolbar.pushMenu = { menu }
        XCTAssertTrue(push.isEnabled)
        push.performClick(nil)
        XCTAssertTrue(menu.opened)
    }

    private final class RecordingMenu: NSMenu {
        var opened = false

        override func popUp(positioning item: NSMenuItem?, at location: NSPoint, in view: NSView?) -> Bool {
            opened = true
            return true
        }
    }

    func testRunningFetchBlocksPushUntilItEnds() async throws {
        let buttons = SheetUI.descendants(of: tab.controller.toolbar).compactMap { $0 as? MenuButton }
        let push = try XCTUnwrap(buttons.first { $0.title == "Push" })
        let main = try tab.ref("main")
        await tab.model.state.remoteActivity.run(.fetch) {
            XCTAssertFalse(push.isEnabled)
            XCTAssertEqual(self.tab.controller.sidebarMenu(for: .branch(main)).entry("Push main")?.isEnabled, false)
        }
        XCTAssertTrue(push.isEnabled)
        XCTAssertEqual(tab.controller.sidebarMenu(for: .branch(main)).entry("Push main")?.isEnabled, true)
    }

    /// Without a remote there is nothing to fetch from: the entries stay visible but disabled, and say why.
    func testFetchMenuIsDisabledWithoutRemotes() async throws {
        try fixture.repo.git("remote", "remove", "origin")
        await tab.model.loader.refresh()
        let menu = tab.fetch.toolbarMenu(tab.controller.commandState)
        XCTAssertEqual(menu.outline, [["Fetch all Remotes (No remote)"], ["Fetch Tags from all Remotes (No remote)"]])
        XCTAssertNil(firstEnabled(menu))
    }

    /// The configured mode leads, marked as the default, below a header that names the upstream; the header never runs.
    func testPullMenuLeadsWithTheDefaultModeBelowItsUpstream() throws {
        let menu = tab.controller.pull.toolbarMenu(tab.controller.commandState)
        let entries = try XCTUnwrap(menu.first)
        XCTAssertEqual(menu.count, 1)
        XCTAssertEqual(entries.first?.plainTitle, "Pull origin/main into main")
        XCTAssertFalse(entries[0].isEnabled)
        XCTAssertEqual(entries.dropFirst().compactMap(\.marker), ["Default"])
        XCTAssertNotNil(entries[1].marker, "the default mode comes first")
        XCTAssertEqual(Set(entries.dropFirst().map(\.plainTitle)), ["Fast-Forward only", "Merge", "Rebase"])
        XCTAssertEqual(firstEnabled(menu), entries[1].plainTitle)
    }

    /// Pull needs an upstream and Push a remote; without one the button is disabled and its tooltip says why.
    func testPullAndPushSayWhyTheyCannotRun() async throws {
        XCTAssertNil(CommandRules.pull(tab.controller.commandState))
        XCTAssertNil(CommandRules.push(tab.controller.commandState))
        try fixture.repo.git("branch", "--unset-upstream", "main")
        await tab.model.loader.refresh()
        XCTAssertEqual(CommandRules.pull(tab.controller.commandState), .noUpstream)
        XCTAssertNil(CommandRules.push(tab.controller.commandState), "the first push sets the upstream")
        XCTAssertEqual(tab.controller.pull.toolbarMenu(tab.controller.commandState).outline, [])
        try fixture.repo.git("remote", "remove", "origin")
        await tab.model.loader.refresh()
        XCTAssertEqual(CommandRules.push(tab.controller.commandState), .noRemote)
        try fixture.repo.git("switch", "-q", "--detach")
        await tab.model.loader.refresh()
        XCTAssertEqual(CommandRules.pull(tab.controller.commandState), .detachedHead)
    }

    func testRefreshUpdatesFetchURLForExistingRemote() async throws {
        let newURL = fixture.origin.path + "/new"
        try fixture.repo.git("remote", "set-url", "origin", newURL)
        await tab.model.loader.refresh()

        XCTAssertEqual(tab.model.state.snapshot.remotes.first?.url, newURL)
        XCTAssertEqual(tab.controller.sidebarModel.content.remotes.first?.url, newURL)
    }

    func testPushMenuPushesToTheUpstreamOrSetsOneFirst() async throws {
        XCTAssertEqual(tab.controller.push.toolbarMenu(tab.controller.commandState).outline, [["Push main to origin/main"], ["Push Tags to origin"]])
        XCTAssertEqual(tab.controller.push.toolbarMenu(tab.controller.commandState).first?.first?.toolTip, "git push origin refs/heads/main:refs/heads/main")
        try fixture.repo.git("branch", "--unset-upstream", "main")
        await tab.model.loader.refresh()
        XCTAssertEqual(firstEnabled(tab.controller.push.toolbarMenu(tab.controller.commandState)), "Push main and Set Upstream…")
    }

    func testPushUsesTheBranchAndUpstreamAsSoonAsTheSnapshotChanges() async throws {
        let repo = fixture.repo
        try repo.git("switch", "-q", "feature")
        let feature = try repo.commit("Feature to push", file: "feature.txt")
        let originalObserver = tab.model.loader.onChange
        defer { tab.model.loader.onChange = originalObserver }
        var offeredCommand: String?
        tab.model.loader.onChange = { [weak tab] change in
            originalObserver?(change)
            guard case .snapshotChanged = change, let tab, tab.model.state.headSHA == feature, offeredCommand == nil else { return }
            let menu = tab.push.toolbarMenu(tab.model.state.commandState)
            offeredCommand = menu.first?.first?.toolTip
            tab.push.pushCurrent()
        }

        await tab.model.loader.refresh()
        XCTAssertEqual(offeredCommand, "git push origin refs/heads/feature:refs/heads/feature")
        if offeredCommand == "git push origin refs/heads/feature:refs/heads/feature" {
            try await waitUntil { (try? self.fixture.origin.objectName("refs/heads/feature")) == feature && !self.tab.model.state.remoteActivity.isRunning(.push) }
        }
        XCTAssertEqual(try fixture.origin.objectName("refs/heads/main"), fixture.head)
    }

    /// A local branch without upstream, checked out or not, is pushed from its menu through the sheet that sets one.
    func testBranchWithoutUpstreamOffersAFirstPush() async throws {
        try fixture.repo.git("branch", "--unset-upstream", "feature")
        await tab.model.loader.refresh()
        let menu = tab.controller.sidebarMenu(for: .branch(try tab.ref("feature")))
        XCTAssertEqual(menu.entry("Push feature…")?.toolTip, "git push -u")
        XCTAssertNil(menu.entry("Push feature"))
    }

    /// Conflicted files get the conflict entries named after the branches, never ours and theirs; "Keep File" only where one side deleted the file.
    func testConflictedFilesOfferTheSidesByName() async throws {
        let repo = fixture.repo
        try repo.commit("base", file: "gone.txt", contents: "x\n")
        try repo.commit("second base", file: "other.txt", contents: "x\n")
        try repo.git("switch", "-q", "-c", "side")
        try repo.commit("side keeps other", file: "other.txt", contents: "theirs\n")
        try repo.commit("side", file: "c.txt", contents: "side\n")
        try repo.git("rm", "-q", "gone.txt")
        try repo.git("commit", "-q", "-m", "delete")
        try repo.git("switch", "-q", "main")
        try repo.commit("main", file: "c.txt", contents: "main\n")
        try repo.commit("main gone", file: "gone.txt", contents: "y\n")
        try repo.git("rm", "-q", "other.txt")
        try repo.git("commit", "-q", "-m", "main deletes other")
        XCTAssertThrowsError(try repo.git("merge", "side"))
        await tab.model.loader.refresh()
        let sides = ConflictSides(ours: .ref(.localBranch("main")), theirs: .ref(.localBranch("side")))

        let both = tab.controller.conflictMenu(for: ["c.txt"], sides: sides)
        XCTAssertEqual(both.first?.map(\.plainTitle), ["Accept side", "Accept main", "Delete File", "Mark as resolved", "Restore Conflict Markers"])
        let deleted = tab.controller.conflictMenu(for: ["gone.txt", "c.txt"], sides: sides)
        XCTAssertNil(deleted.joined().first { $0.plainTitle == "Keep File" }, "c.txt has both sides")
        let conflictedFile = file("gone.txt", .unstaged, state: .unmerged)
        let oneSided = tab.fileMenus.fileMenu(for: [conflictedFile])
        XCTAssertNotNil(oneSided.entry("Keep File"))
        XCTAssertNotNil(oneSided.entry("Delete File"))
        XCTAssertNil(oneSided.entry("Accept side"))
        XCTAssertNil(oneSided.entry("Accept main"))
        XCTAssertNotNil(deleted.entry("Accept side"), "Mixed conflicts still need the choice of a particular side")

        let opposite = tab.controller.conflictMenu(for: ["gone.txt", "other.txt"], sides: sides)
        XCTAssertNotNil(opposite.entry("Accept side"))
        XCTAssertNotNil(opposite.entry("Accept main"))
        try XCTUnwrap(opposite.entry("Keep File")).run()
        try await waitUntil { self.tab.model.state.status?.conflicted.map(\.path) == ["c.txt"] }
        XCTAssertEqual(try String(contentsOf: repo.url.appendingPathComponent("gone.txt"), encoding: .utf8), "y\n")
        XCTAssertEqual(try String(contentsOf: repo.url.appendingPathComponent("other.txt"), encoding: .utf8), "theirs\n")

        try XCTUnwrap(both.entry("Accept side")).run()
        try await waitUntil { self.tab.model.state.status?.conflicted.isEmpty == true }
        XCTAssertEqual(try String(contentsOf: repo.url.appendingPathComponent("c.txt"), encoding: .utf8), "side\n")
    }

    /// Stashing only staged changes needs some; stashing everything stays the main part's action.
    func testStashMenuOffersStagedOnlyWithStagedChanges() async throws {
        try fixture.repo.write("one.txt", "edited\n")
        await tab.model.loader.refresh()
        XCTAssertEqual(tab.controller.createStash.toolbarMenu(tab.controller.commandState).outline.joined().map { $0 }, ["Stash all changes", "Stash with Message…", "Stash staged changes only (Nothing staged)"])
        try fixture.repo.git("add", "one.txt")
        await tab.model.loader.refresh()
        XCTAssertTrue(tab.controller.createStash.toolbarMenu(tab.controller.commandState).entry("Stash staged changes only")?.isEnabled ?? false)
    }

    // MARK: File menu

    private func file(_ path: String, _ source: DiffSource, state: FileState? = .modified) -> FileTarget {
        FileTarget(selection: FileSelection(path: path, originalPath: nil, source: source), state: state)
    }

    /// One changed file: stage or discard, open it, copy its path (⌥ for the full path).
    func testFileMenuOfOneUnstagedFile() throws {
        try fixture.repo.write("one.txt", "edited\n")
        let menu = tab.fileMenus.fileMenu(for: [file("one.txt", .unstaged)])
        XCTAssertEqual(menu.outline[0], ["Stage", "Discard…"])
        XCTAssertEqual(menu.outline[1].first, "Open in diff tool")
        XCTAssertEqual(menu.outline[1].suffix(2), ["Open with default app", "Show in Finder"])
        XCTAssertEqual(menu.outline[2], ["Copy path", "Copy full path"])
        XCTAssertTrue(menu[2][1].isOptionAlternate)
        XCTAssertEqual(menu.outline.count, 3, "nothing rewrites a working-directory file beyond Discard")
    }

    /// An untracked file is discarded like a tracked one; it goes to the Trash, which the question says.
    func testDiscardingAnUntrackedFileMovesItToTheTrash() async throws {
        try fixture.repo.write("new.txt", "new\n")
        await tab.model.loader.refresh()
        let menu = tab.fileMenus.fileMenu(for: [file("new.txt", .untracked, state: .added)])
        XCTAssertEqual(menu.outline[0], ["Stage", "Discard…"])
        tab.prompter.replies = [.confirm]
        try XCTUnwrap(menu.entry("Discard…")).run()
        let path = fixture.repo.url.appendingPathComponent("new.txt").path
        try await waitUntil { !FileManager.default.fileExists(atPath: path) }
        XCTAssertEqual(tab.prompter.asked, ["Discard Changes?"])
    }

    func testDiscardingAnUntrackedHunkKeepsTheFileInTheTrash() async throws {
        let path = "untracked-hunk.txt"
        try fixture.repo.write(path, "new\n")
        await tab.model.loader.refresh()
        let read = try await tab.model.state.worktree.diff(of: path, in: .untracked)
        let diff = try XCTUnwrap(read)
        let hunk = try XCTUnwrap(diff.hunks.first)
        let url = fixture.repo.url.appendingPathComponent(path)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        tab.prompter.replies = [.confirm]
        tab.controller.staging.discard(hunk, of: diff, untracked: true)
        try await waitUntil { !FileManager.default.fileExists(atPath: url.path) }

        // A move to the Trash keeps a directory entry for the open file. Unlinking it leaves none.
        var metadata = stat()
        XCTAssertEqual(fstat(handle.fileDescriptor, &metadata), 0)
        XCTAssertGreaterThan(metadata.st_nlink, 0)
        XCTAssertEqual(tab.prompter.asked, ["Discard Changes?"])
    }

    /// With several files an entry that does not fit every one stays visible and says why.
    func testFileMenuOfMixedFilesExplainsDisabledEntries() throws {
        let menu = tab.fileMenus.fileMenu(for: [file("one.txt", .unstaged), file("two.txt", .staged)])
        XCTAssertEqual(menu.entry("Stage")?.disabledReason, "Not every selected file has unstaged changes")
        XCTAssertEqual(menu.entry("Unstage")?.disabledReason, "Not every selected file is staged")
        XCTAssertEqual(menu.entry("Open in diff tool")?.disabledReason, "The diff tool opens one file at a time")
    }

    /// Files of a commit can be restored or reverted, but only when they all belong to the same commit.
    func testFileMenuOfCommitFilesRestoresOnlyWithinOneCommit() throws {
        let head = try XCTUnwrap(tab.model.state.history.rowIndex(of: fixture.head).map { tab.model.state.history.commits[$0] })
        let tagged = try XCTUnwrap(tab.model.state.history.rowIndex(of: fixture.tagged).map { tab.model.state.history.commits[$0] })
        let same = tab.fileMenus.fileMenu(for: [file("three.txt", .commit(head))])
        XCTAssertEqual(same.outline.last, ["Restore from this Commit", "Revert changes of this Commit"])
        let mixed = tab.fileMenus.fileMenu(for: [file("three.txt", .commit(head)), file("two.txt", .commit(tagged))])
        XCTAssertEqual(mixed.entry("Restore from this Commit")?.disabledReason, "The selected files belong to different Commits")
    }

    func testRestoreUsesTheSourceOfEachSelectedFile() async throws {
        let repo = fixture.repo
        try repo.git("rm", "one.txt", "two.txt")
        let revision = try repo.commit("remove two and edit three", file: "three.txt", contents: "edited\n")
        await tab.model.loader.refresh()
        let commit = tab.model.state.history.commits[try tab.row(of: revision)]
        let deleted = [file("one.txt", .commit(commit), state: .deleted), file("two.txt", .commit(commit), state: .deleted)]
        XCTAssertNotNil(tab.fileMenus.fileMenu(for: deleted).entry("Restore version before this Commit"))

        try repo.write("three.txt", "local edit\n")
        tab.prompter.replies = [.confirm]
        let mixed = tab.fileMenus.fileMenu(for: deleted + [file("three.txt", .commit(commit))])
        try XCTUnwrap(mixed.entry("Restore selected Versions")).run()
        let expected = ["git restore --source=\(fixture.head.short)", "git restore --source=\(revision.short)"]
        try await waitUntil {
            self.tab.model.statusLine.notes.compactMap { note -> String? in
                if case .command(let command) = note { return command }
                return nil
            } == expected
        }
        XCTAssertEqual(tab.prompter.lastNames, "one.txt\ntwo.txt\n← \(fixture.head.short)\nthree.txt\n← \(revision.short)")
        XCTAssertEqual(try String(contentsOf: repo.url.appendingPathComponent("one.txt"), encoding: .utf8), "c1\n")
        XCTAssertEqual(try String(contentsOf: repo.url.appendingPathComponent("three.txt"), encoding: .utf8), "edited\n")
    }

    func testRestoringFromCommitAsksBeforeOverwritingLocalEdits() async throws {
        let head = try XCTUnwrap(tab.model.state.history.rowIndex(of: fixture.head).map { tab.model.state.history.commits[$0] })
        let url = fixture.repo.url.appendingPathComponent("three.txt")
        let committed = try String(contentsOf: url, encoding: .utf8)
        try fixture.repo.write("three.txt", "local edit\n")
        tab.prompter.replies = [.confirm]
        let menu = tab.fileMenus.fileMenu(for: [file("three.txt", .commit(head))])
        try XCTUnwrap(menu.entry("Restore from this Commit")).run()

        try await waitUntil { (try? String(contentsOf: url, encoding: .utf8)) == committed }
        XCTAssertEqual(tab.prompter.asked, ["Restore File?"])
    }

    // MARK: Diff options

    /// Ignoring all whitespace and only its amount exclude each other; the checkmarks follow the options.
    func testDiffOptionsShowTheirStateAndExcludeEachOther() throws {
        var options = DiffOptions()
        options.whitespace.ignoring = .all
        let header = DiffHeaderView()
        let file = FileSelection(path: "file.txt", originalPath: nil, source: .unstaged)
        header.show(file, diff: nil, mode: .diff, options: options)
        var changed: DiffOptions?
        header.onOptionsChange = { changed = $0 }

        let menu = try XCTUnwrap(header.optionsButton.menu)
        let items = menu.items.dropFirst()
        XCTAssertEqual(items.map { $0.isSeparatorItem ? "|" : $0.title }, ["Show invisible characters", "|", "Word diff", "|", "Ignore whitespace", "Ignore whitespace changes", "Ignore blank lines"])
        XCTAssertEqual(items.filter { $0.state == .on }.map(\.title), ["Ignore whitespace"])

        let title = "Ignore whitespace changes"
        let item = try XCTUnwrap(menu.item(withTitle: title))
        menu.performActionForItem(at: menu.index(of: item))
        XCTAssertEqual(changed?.whitespace.ignoring, .changes)

        let updatedMenu = try XCTUnwrap(header.optionsButton.menu)
        let checked = try XCTUnwrap(updatedMenu.item(withTitle: title))
        XCTAssertEqual(checked.state, .on)
        XCTAssertEqual(updatedMenu.item(withTitle: "Ignore whitespace")?.state, .off)
        updatedMenu.performActionForItem(at: updatedMenu.index(of: checked))
        XCTAssertEqual(changed?.whitespace.ignoring, .nothing, "choosing the checked option turns it off")
    }
}

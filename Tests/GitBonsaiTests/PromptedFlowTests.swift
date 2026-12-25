import GitBonsaiTestSupport
import AppKit
import GitEngine
import System
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Flows that ask through `Prompting` or drive an AppKit form against a fixture repository.
@MainActor
final class PromptedFlowTests: XCTestCase {
    private var repo: FixtureRepo!
    private var tab: TabFixture!

    override func setUp() async throws {
        repo = try FixtureRepo(name: "prompted")
        _ = try repo.commit("a", file: "a.txt")
        _ = try repo.commit("b", file: "b.txt")
        _ = try repo.commit("c", file: "c.txt")
        tab = TabFixture(repo)
        try await tab.load()
    }

    override func tearDown() async throws {
        tab.context.lifecycle.close()
        repo.remove()
    }

    private func subjects() throws -> [String] {
        try repo.git("log", "--format=%s").split(separator: "\n").map(String.init)
    }

    /// Amend loads the last message into the form; committing replaces HEAD instead of adding a commit, and the form is empty again afterwards.
    func testCommitWithAmendReplacesHead() async throws {
        let parent = try repo.objectName("HEAD~1")
        let form = tab.controller.commitFormController.view
        tab.controller.amendAtEditStop()
        try await waitUntil { form.subjectText == "c" }
        form.subjectText = "c, amended"
        form.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        let button = try XCTUnwrap(form.subviews.compactMap { $0 as? PushButton }.first)
        XCTAssertTrue(button.isEnabled)
        button.performClick(nil)
        try await waitUntil { (try? self.subjects().first) == "c, amended" && !form.isAmend }
        XCTAssertEqual(try subjects(), ["c, amended", "b", "a"])
        XCTAssertEqual(try repo.objectName("HEAD~1"), parent)
        XCTAssertEqual(form.subjectText, "")
        XCTAssertEqual(tab.prompter.reports, [])
    }

    func testWorktreeSwitchRestoresDraftDuringAmend() async throws {
        let linked = repo.url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: linked) }
        try repo.git("worktree", "add", "-q", "-b", "other", linked.path, "HEAD~1")
        await tab.model.loader.refresh()
        let other = try XCTUnwrap(tab.model.state.snapshot.worktree(at: FilePath(linked.path))?.worktree)
        let original = tab.model.state.worktree
        let form = tab.controller.commitFormController.view
        form.subjectText = "draft"
        form.bodyText = "keep this body"
        tab.controller.commitFormController.select(.amend)
        try? await waitUntil { form.subjectText == "c" }
        XCTAssertEqual(form.subjectText, "c")

        tab.controller.switchWorktree(to: other)
        XCTAssertFalse(form.isAmend)
        XCTAssertEqual(form.subjectText, "draft")
        XCTAssertEqual(form.bodyText, "keep this body")

        // Switch back before the second HEAD read can finish.
        tab.controller.commitFormController.select(.amend)
        tab.controller.switchWorktree(to: original)
        await tab.model.loader.refresh()
        XCTAssertFalse(form.isAmend)
        XCTAssertEqual(form.subjectText, "draft")
        XCTAssertEqual(form.bodyText, "keep this body")
    }

    func testWorkingTreeComparisonReloadsWhenAnAlreadyModifiedFileChanges() async throws {
        try repo.write("c.txt", "c\none\n")
        await tab.model.loader.refresh()
        let statusBefore = try await tab.model.state.worktree.status()
        let head = try XCTUnwrap(tab.model.state.headSHA)
        let commit = try XCTUnwrap(tab.model.state.history.commits.first { $0.id == head })
        let window = Snapshot.window(for: tab.controller.view, size: Theme.Window.defaultSize, appearance: .aqua)
        defer {
            tab.controller.comparison?.cancel()
            tab.context.lifecycle.close()
            window.close()
        }

        tab.controller.history.compareWithWorkingDirectory(commit)
        let comparison = try XCTUnwrap(tab.controller.comparison)
        func linesAdded() -> Int? { comparison.list?.models.first { $0.selection.path == "c.txt" }?.stat?.added }
        try await waitUntil { linesAdded() == 1 }

        try repo.write("c.txt", "c\none\ntwo\n")
        let statusAfter = try await tab.model.state.worktree.status()
        XCTAssertEqual(statusAfter, statusBefore)
        tab.controller.becameVisible()
        try? await waitUntil { linesAdded() == 2 }
        XCTAssertEqual(linesAdded(), 2, "The working tree comparison still shows the previous file content")
        XCTAssertTrue(tab.controller.comparison === comparison)
    }

    /// Selects `commits` in the history once the files of `broken` can no longer be read, and waits for the comparison.
    private func compare(_ commits: [String], breaking broken: String) async throws -> ComparisonDetail {
        let tree = try repo.objectName("\(broken)^{tree}").rawValue
        try FileManager.default.removeItem(at: repo.url.appendingPathComponent(".git/objects/\(tree.prefix(2))/\(tree.dropFirst(2))"))
        let rows = IndexSet(try commits.map { try tab.row(of: try repo.objectName($0)) })
        tab.controller.history.select(rows: rows, scrollTo: rows.first!)
        let comparison = try XCTUnwrap(tab.controller.comparison)
        try await waitUntil { !comparison.isBusy }
        return comparison
    }

    func testComparisonThatCannotBeReadShowsGitsReason() async throws {
        let comparison = try await compare(["HEAD", "HEAD~2"], breaking: "HEAD~2")
        XCTAssertEqual(comparison.list?.models.count, 0)
        let summary = try XCTUnwrap(comparison.filesHeader?.stringValue)
        XCTAssertTrue(summary.hasPrefix("The files could not be read: fatal: "), summary)
    }

    func testSeparateCommitsShowTheReadableFilesBesideGitsReason() async throws {
        _ = try repo.commit("d", file: "d.txt")
        await tab.model.loader.refresh()
        let broken = try repo.objectName("HEAD~2")
        let comparison = try await compare(["HEAD", "HEAD~2", "HEAD~3"], breaking: "HEAD~2")
        XCTAssertEqual(comparison.list?.models.map(\.selection.path), ["d.txt", "a.txt"])
        XCTAssertEqual(comparison.filesHeader?.stringValue, "2 files · +2")
        let titles = try XCTUnwrap(comparison.list?.sections.map(\.title))
        XCTAssertEqual(titles.count, 3)
        XCTAssertTrue(titles[1].hasPrefix("\(broken.short) unreadable: "), titles[1])
    }

    func testCommitAllCommandKeepsItsScopeWhenSubmittingTheForm() async throws {
        try repo.write("untracked.txt", "included by Commit All")
        await tab.model.loader.refresh()
        let command = try XCTUnwrap(tab.controller.allCommands().first { $0.id == CommandSpec.commitAll.id })
        guard case .run(let openForm) = command.action else { return XCTFail("Expected Commit All to open the form") }
        openForm()

        let form = tab.controller.commitFormController.view
        form.subjectText = "include untracked"
        form.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        let button = try XCTUnwrap(form.subviews.compactMap { $0 as? PushButton }.first)
        guard button.isEnabled else { return XCTFail("Commit All must enable submission with only an untracked file") }
        button.performClick(nil)
        try await waitUntil { form.subjectText.isEmpty }
        XCTAssertEqual(try repo.git("show", "HEAD:untracked.txt").trimmingCharacters(in: .newlines), "included by Commit All")

        try repo.write("second.txt", "wait for staging")
        await tab.model.loader.refresh()
        form.subjectText = "ordinary commit"
        form.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertFalse(button.isEnabled, "The next draft starts with the normal staged-only scope")
    }

    func testCommitAllShortcutStagesTrackedAndUntrackedFiles() async throws {
        try repo.write("a.txt", "edited\n")
        try repo.write("new.txt", "new\n")
        await tab.model.loader.refresh()
        let row = try XCTUnwrap(tab.model.currentRow)
        tab.controller.history.select(row: row, scroll: false)
        let form = tab.controller.commitFormController.view
        form.subjectText = "everything"
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: KeyCode.return))
        XCTAssertTrue(form.performKeyEquivalent(with: event))
        try await waitUntil { (try? self.subjects().first) == "everything" && form.subjectText.isEmpty }
        XCTAssertEqual(try repo.git("show", "HEAD:a.txt").trimmingCharacters(in: .newlines), "edited")
        XCTAssertEqual(try repo.git("show", "HEAD:new.txt").trimmingCharacters(in: .newlines), "new")
        XCTAssertEqual(tab.prompter.reports, [])
    }

    func testCreatingABranchWithCheckoutSwitchesToIt() async throws {
        let parent = SheetUI.parent(for: tab)
        defer { SheetUI.close(parent) }
        tab.controller.showBranchCreation(from: nil)

        let sheet = try await SheetUI.presented(on: parent)
        let start = try SheetUI.control(RefPickerButton.self, identifiedBy: "branchWorktree.start", in: sheet)
        let checkout = try SheetUI.control(Checkbox.self, identifiedBy: "branchWorktree.checkout", in: sheet)
        XCTAssertEqual(start.item?.kind, .head(branch: .localBranch("main")))
        XCTAssertTrue(checkout.isOn)
        try await submitCreation(in: sheet, on: parent, name: "topic")

        XCTAssertEqual(try repo.git("branch", "--show-current"), "topic")
        XCTAssertEqual(try repo.objectName("topic"), try repo.objectName("main"))
    }

    func testCreateBranchFromRemoteStartsAtExactRefDespiteMatchingLocalName() async throws {
        let remote = Ref.remoteBranch("topic", on: "origin")
        let tip = try repo.objectName("HEAD~1")
        try repo.git("update-ref", remote.rawValue, tip.rawValue)
        try repo.git("branch", remote.shortName, "HEAD")
        await tab.model.loader.refresh()
        let parent = SheetUI.parent(for: tab)
        defer { SheetUI.close(parent) }
        let menu = tab.controller.sidebarMenu(for: .branch(remote))
        try XCTUnwrap(menu.entry("Create Branch…")).run()

        let sheet = try await SheetUI.presented(on: parent)
        let start = try SheetUI.control(RefPickerButton.self, identifiedBy: "branchWorktree.start", in: sheet)
        let checkout = try SheetUI.control(Checkbox.self, identifiedBy: "branchWorktree.checkout", in: sheet)
        XCTAssertEqual(start.item?.ref, remote)
        XCTAssertEqual(start.item?.kind, .remoteBranch(remote: "origin"))
        if checkout.isOn { checkout.performClick(nil) }
        try await submitCreation(in: sheet, on: parent, name: "copy")

        XCTAssertEqual(try repo.objectName("copy"), tip)
        XCTAssertEqual(try repo.git("branch", "--show-current"), "main")
    }

    func testBranchMenuCreatesWorktreeForThePreselectedBranch() async throws {
        try repo.git("branch", "topic", "HEAD~1")
        await tab.model.loader.refresh()
        let path = FilePath(repo.path).appending("linked")
        defer { _ = try? repo.git("worktree", "remove", path.string) }
        let parent = SheetUI.parent(for: tab)
        defer { SheetUI.close(parent) }
        let menu = tab.controller.sidebarMenu(for: .branch(.localBranch("topic")))
        try XCTUnwrap(menu.entry("Create Worktree…")).run()

        let sheet = try await SheetUI.presented(on: parent)
        let start = try SheetUI.control(RefPickerButton.self, identifiedBy: "branchWorktree.start", in: sheet)
        XCTAssertEqual(start.item?.ref, .localBranch("topic"))
        try await submitCreation(in: sheet, on: parent, path: path)

        XCTAssertEqual(try repo.git("-C", path.string, "branch", "--show-current"), "topic")
        XCTAssertEqual(try repo.git("-C", path.string, "rev-parse", "HEAD"), try repo.git("rev-parse", "topic"))
        XCTAssertEqual(try repo.git("branch", "--show-current"), "main")
    }

    func testCommitMenuCanCreateADetachedWorktreeAtThePreselectedCommit() async throws {
        let start = try repo.objectName("HEAD~1")
        let path = FilePath(repo.path).appending("detached")
        defer { _ = try? repo.git("worktree", "remove", path.string) }
        let parent = SheetUI.parent(for: tab)
        defer { SheetUI.close(parent) }
        let menu = tab.controller.rowMenu(for: start)
        try XCTUnwrap(menu.entry("Create Worktree…")).run()

        let sheet = try await SheetUI.presented(on: parent)
        let picker = try SheetUI.control(RefPickerButton.self, identifiedBy: "branchWorktree.start", in: sheet)
        XCTAssertEqual(picker.item?.revision, start.revision)
        try await submitCreation(in: sheet, on: parent, path: path)

        XCTAssertEqual(try repo.git("-C", path.string, "rev-parse", "HEAD"), start.rawValue)
        XCTAssertEqual(try repo.git("-C", path.string, "branch", "--show-current"), "")
        XCTAssertEqual(try repo.git("branch", "--show-current"), "main")
    }

    func testWorktreesPlusStartsItsNewBranchAtTheCurrentWorktreeHead() async throws {
        let start = try repo.objectName("HEAD~1")
        try repo.git("branch", "available", "HEAD~2")
        let currentPath = FilePath(repo.path).appending("current")
        try repo.git("worktree", "add", "-b", "current", currentPath.string, start.rawValue)
        defer { _ = try? repo.git("worktree", "remove", currentPath.string) }
        await tab.model.loader.refresh()
        let current = try XCTUnwrap(tab.model.state.snapshot.worktree(at: currentPath)?.worktree)
        tab.controller.switchWorktree(to: current)

        let path = FilePath(repo.path).appending("linked")
        defer { _ = try? repo.git("worktree", "remove", path.string) }
        let parent = SheetUI.parent(for: tab)
        defer { SheetUI.close(parent) }
        let open = try XCTUnwrap(tab.controller.sidebar.onNewWorktree)
        open()

        let sheet = try await SheetUI.presented(on: parent)
        let picker = try SheetUI.control(RefPickerButton.self, identifiedBy: "branchWorktree.start", in: sheet)
        XCTAssertEqual(picker.item?.commit.id, start)
        try await submitCreation(in: sheet, on: parent, name: "topic", path: path)

        XCTAssertEqual(try repo.git("-C", path.string, "branch", "--show-current"), "topic")
        XCTAssertEqual(try repo.git("-C", path.string, "rev-parse", "HEAD"), start.rawValue)
        XCTAssertEqual(try repo.git("-C", currentPath.string, "branch", "--show-current"), "current")
        XCTAssertEqual(try repo.git("branch", "--show-current"), "main")
    }

    func testNewBranchCanCheckOutInItsOwnWorktree() async throws {
        let start = try repo.objectName("HEAD~1")
        let path = FilePath(repo.path).appending("linked")
        defer { _ = try? repo.git("worktree", "remove", path.string) }
        let parent = SheetUI.parent(for: tab)
        defer { SheetUI.close(parent) }
        let menu = tab.controller.rowMenu(for: start)
        try XCTUnwrap(menu.entry("Create Branch…")).run()

        let sheet = try await SheetUI.presented(on: parent)
        let worktree = try SheetUI.control(Checkbox.self, identifiedBy: "branchWorktree.worktree", in: sheet)
        worktree.performClick(nil)
        try await submitCreation(in: sheet, on: parent, name: "topic", path: path)

        XCTAssertEqual(try repo.git("-C", path.string, "branch", "--show-current"), "topic")
        XCTAssertEqual(try repo.git("-C", path.string, "rev-parse", "HEAD"), start.rawValue)
        XCTAssertEqual(try repo.git("branch", "--show-current"), "main")
    }

    private func submitCreation(in sheet: NSWindow, on parent: NSWindow, name: String? = nil, path: FilePath? = nil) async throws {
        if let name {
            let field = try SheetUI.control(NSTextField.self, identifiedBy: "branchWorktree.name", in: sheet)
            SheetUI.enter(name, in: field)
        }
        if let path {
            let field = try SheetUI.control(NSTextField.self, identifiedBy: "branchWorktree.path", in: sheet)
            SheetUI.enter(path.string, in: field)
        }
        let create = try SheetUI.control(NSControl.self, identifiedBy: "branchWorktree.create", in: sheet)
        try await waitUntil { create.isEnabled }
        create.performClick(nil)
        try await waitUntil { parent.attachedSheet == nil }
    }

    /// The rebase rewrote HEAD: whatever was selected before, the history shows the new HEAD afterwards.
    func testInteractiveRebaseSelectsTheNewHead() async throws {
        tab.prompter.rebaseTodoAnswer = { model in
            guard let index = model.steps.indices.first(where: { model.subject(at: $0) == "b" }) else { return false }
            model.setAction(.drop, at: index)
            return true
        }
        let base = try XCTUnwrap(tab.model.state.history.commits.first { $0.subject == "a" })
        tab.controller.history.select(row: try XCTUnwrap(tab.model.state.history.rowIndex(of: base.id)), scroll: false)
        tab.interactiveRebase.planRebase(branch: .localBranch("main"), onto: base, namedRef: nil, detection: .plain(moving: 0))
        try await waitUntil { (try? self.subjects()) == ["c", "a"] }
        try await waitUntil {
            guard let head = self.tab.model.state.headSHA, let row = self.tab.model.state.history.rowIndex(of: head) else { return false }
            return self.tab.controller.history.selectedRows == [row] && self.tab.model.state.history.commits[row].subject == "c"
        }
    }

    func testFormRendersPillsInTitleAndInfo() async throws {
        let branch = Ref.localBranch("topic")
        let title = RefString(marked: "Rename \(branch.pill.marked)")
        let info = RefString(marked: "Update \(Pill.path("notes.txt").marked)")
        let form = FormSheet(title: .verbatim(title), info: .verbatim(info), confirm: .verbatim("Rename"))

        let parent = Snapshot.window(for: NSView(), size: Theme.Window.defaultSize, appearance: .aqua)
        defer { SheetUI.dismiss(on: parent); parent.close() }
        let presentation = Task { await form.run(on: parent) }
        let window = try await SheetUI.presented(on: parent)
        let heading = try SheetUI.control(NSTextField.self, identifiedBy: "dialog.title", in: window)
        let content = try XCTUnwrap(window.contentView)
        let infoLabel = try XCTUnwrap(SheetUI.descendants(of: content).compactMap { $0 as? NSTextField }.first { $0 !== heading })
        XCTAssertEqual(heading.accessibilityLabel(), "Rename topic")
        XCTAssertTrue(heading.attributedStringValue.string.contains("\u{fffc}"))
        XCTAssertTrue(infoLabel.attributedStringValue.string.contains("\u{fffc}"))
        SheetUI.dismiss(on: parent)
        _ = await presentation.value
    }
}

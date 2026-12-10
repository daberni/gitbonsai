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
        let button = try XCTUnwrap(form.subviews.compactMap { $0 as? PrimaryButton }.first)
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

    func testCommitAllCommandKeepsItsScopeWhenSubmittingTheForm() async throws {
        try repo.write("untracked.txt", "included by Commit All")
        await tab.model.loader.refresh()
        let command = try XCTUnwrap(tab.controller.allCommands().first { $0.id == CommandSpec.commitAll.id })
        guard case .run(let openForm) = command.action else { return XCTFail("Expected Commit All to open the form") }
        openForm()

        let form = tab.controller.commitFormController.view
        form.subjectText = "include untracked"
        form.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        let button = try XCTUnwrap(form.subviews.compactMap { $0 as? PrimaryButton }.first)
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
        let checkout = try SheetUI.control(LabeledCheckbox.self, identifiedBy: "branchWorktree.checkout", in: sheet)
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
        let checkout = try SheetUI.control(LabeledCheckbox.self, identifiedBy: "branchWorktree.checkout", in: sheet)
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
        let worktree = try SheetUI.control(LabeledCheckbox.self, identifiedBy: "branchWorktree.worktree", in: sheet)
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

    /// What the sheet leaves in the model is the todo git runs: dropping "b" in place on "a" leaves "c" on top of "a".
    func testInteractiveRebaseRunsTheTodoAsEdited() async throws {
        tab.prompter.rebaseTodoAnswer = { question in
            guard let index = question.model.steps.indices.first(where: { question.model.subject(at: $0) == "b" }) else { return false }
            question.model.setAction(.drop, at: index)
            return true
        }
        let base = try XCTUnwrap(tab.model.state.history.commits.first { $0.subject == "a" })
        tab.interactiveRebase.planRebase(branch: .localBranch("main"), onto: base, namedRef: nil, detection: .plain(moving: 0))
        try await waitUntil { (try? self.subjects()) == ["c", "a"] }
        XCTAssertEqual(tab.prompter.asked, ["Interactive Rebase"])
        XCTAssertEqual(tab.prompter.reports, [])
    }

    /// The rebase rewrote HEAD: whatever was selected before, the history shows the new HEAD afterwards.
    func testInteractiveRebaseSelectsTheNewHead() async throws {
        tab.prompter.rebaseTodoAnswer = { question in
            guard let index = question.model.steps.indices.first(where: { question.model.subject(at: $0) == "b" }) else { return false }
            question.model.setAction(.drop, at: index)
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

    /// A cancelled sheet runs nothing.
    func testCancelledInteractiveRebaseLeavesTheHistory() async throws {
        let head = try repo.objectName("HEAD")
        let base = try XCTUnwrap(tab.model.state.history.commits.first { $0.subject == "a" })
        tab.interactiveRebase.planRebase(branch: .localBranch("main"), onto: base, namedRef: nil, detection: .plain(moving: 0))
        try await waitUntil { self.tab.prompter.asked == ["Interactive Rebase"] }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(try repo.objectName("HEAD"), head)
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
        let heading = try SheetUI.control(NSTextField.self, identifiedBy: "confirmation.heading", in: window)
        let content = try XCTUnwrap(window.contentView)
        let body = try XCTUnwrap(SheetUI.descendants(of: content).compactMap { $0 as? ConfirmationBody }.first)
        let infoLabel = try XCTUnwrap(body.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(heading.accessibilityLabel(), "Rename topic")
        XCTAssertTrue(heading.attributedStringValue.string.contains("\u{fffc}"))
        XCTAssertTrue(infoLabel.attributedStringValue.string.contains("\u{fffc}"))
        SheetUI.dismiss(on: parent)
        _ = await presentation.value
    }

    func testRebasePickerShowsSuccessfulInPlaceSelectionAsANote() async throws {
        let (picker, model, _, inPlace) = try await rebaseBasePicker()
        let window = Snapshot.window(for: picker, size: Theme.Window.defaultSize, appearance: .aqua)
        defer { window.close() }
        window.orderFront(nil)
        let button = try SheetUI.control(RefPickerButton.self, identifiedBy: "rebase.base", in: window)
        let status = try SheetUI.control(NSTextField.self, identifiedBy: "rebase.baseStatus", in: window)
        let initialNote = status.stringValue

        try selectBase(inPlace.title, using: button)
        XCTAssertFalse(picker.hasAppliedSelection)

        try await waitUntil { model.range.base == inPlace.commit.id && status.stringValue != initialNote }
        XCTAssertTrue(picker.hasAppliedSelection)
        XCTAssertEqual(model.plan.base, inPlace.commit.id)
        XCTAssertEqual(status.textColor, Theme.inkMuted)
    }

    func testRebasePickerKeepsAppliedBaseWhenANewSelectionIsSuperseded() async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("gitbonsai-ref-picker-\(UUID().uuidString)")
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let git = directory.appendingPathComponent("git")
        let hold = git.appendingPathExtension("hold")
        let started = git.appendingPathExtension("started")
        // Keep the first read pending while AppKit closes and reopens the popover.
        let script = """
        #!/bin/sh
        : > "$0.started"
        while [ -e "$0.hold" ]; do sleep 0.02; done
        exec /usr/bin/git "$@"
        """
        try script.write(to: git, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: git.path)
        try Data().write(to: hold)

        let (picker, model, applied, inPlace) = try await rebaseBasePicker(gitPath: FilePath(git.path))
        let window = Snapshot.window(for: picker, size: Theme.Window.defaultSize, appearance: .aqua)
        defer { window.close() }
        window.orderFront(nil)
        let button = try SheetUI.control(RefPickerButton.self, identifiedBy: "rebase.base", in: window)
        let staleReload = expectation(description: "The superseded selection must not reload the plan")
        staleReload.isInverted = true
        model.onReload = { staleReload.fulfill() }

        try selectBase(inPlace.title, using: button)
        try? await waitUntil { files.fileExists(atPath: started.path) && !button.isOpen }
        XCTAssertTrue(files.fileExists(atPath: started.path))
        XCTAssertFalse(picker.hasAppliedSelection)
        try? await waitUntil {
            button.performClick(nil)
            return self.visibleRefTable() != nil
        }
        try selectBase(applied.title, using: button)
        try files.removeItem(at: hold)

        await fulfillment(of: [staleReload], timeout: 1)
        XCTAssertTrue(picker.hasAppliedSelection)
        XCTAssertEqual(model.plan.base, applied.commit.id)
        XCTAssertEqual(button.accessibilityValue() as? String, applied.title)
    }

    private func selectBase(_ title: String, using button: RefPickerButton) throws {
        button.performClick(nil)
        let table = try XCTUnwrap(visibleRefTable(), "The ref picker did not open")
        let row = (0..<table.numberOfRows).lazy.compactMap {
            table.view(atColumn: 0, row: $0, makeIfNecessary: true)
        }.first { $0.accessibilityLabel() == title }
        XCTAssertTrue(try XCTUnwrap(row, "Missing base \(title)").accessibilityPerformPress())
    }

    private func visibleRefTable() -> NSTableView? {
        NSApp.windows.lazy.filter(\.isVisible).compactMap {
            SheetUI.find(NSTableView.self, identifiedBy: "refPicker.results", in: $0)
        }.first
    }

    private func rebaseBasePicker(gitPath: FilePath? = nil) async throws -> (RebaseBasePicker, InteractiveRebaseUseCase.Model, RefCatalog.Item, RefCatalog.Item) {
        let base = try XCTUnwrap(tab.model.state.history.commits.first { $0.subject == "a" })
        let target = try XCTUnwrap(tab.model.state.history.commits.first { $0.subject == "b" })
        let worktree = tab.model.state.worktree
        let range = try await worktree.rebaseRange(from: base.id, onto: target.id)
        let model = InteractiveRebaseUseCase.Model(branch: .localBranch("main"), range: range, target: target, namedRef: nil, branches: [:], published: 0, upstream: nil, hasLocalChanges: false)
        let applied = RefCatalog.Item.commit(CommitSummary(id: base.id, date: base.committerDate, subject: base.subject))
        let inPlace = RefCatalog.Item.commit(CommitSummary(id: target.id, date: target.committerDate, subject: target.subject))
        let catalog = RefCatalog(refs: RefListing(), current: [applied, inPlace])
        let pickerWorktree = gitPath.map {
            let repository = Repository(commonDirectory: worktree.repository.commonDirectory, gitPath: $0)
            return Worktree(path: worktree.path, head: worktree.head, isMain: worktree.isMain, repository: repository)
        } ?? worktree
        let picker = RebaseBasePicker(base: applied, catalog: catalog, worktree: pickerWorktree, initialNote: .plain, model: model)
        return (picker, model, applied, inPlace)
    }

    func testRewordHeadAloneAmendsWithoutIncludingStagedChanges() async throws {
        try repo.write("staged.txt", "staged\n")
        try repo.git("add", "staged.txt")
        await tab.model.loader.refresh()
        let commit = try XCTUnwrap(tab.model.state.history.commits.first { $0.subject == "c" })
        let tree = try repo.objectName("HEAD^{tree}")
        let before = try repo.objectName("HEAD")
        let host = FakeMessageHost()
        let reword = RewordUseCase(context: tab.context.repositoryContext, host: host, rebase: InteractiveRebaseUseCase(context: tab.context.repositoryContext))
        reword.begin(commit)
        let editor = try XCTUnwrap(host.editor)
        try await waitUntil { editor.canSave }
        XCTAssertEqual(editor.note?.stagedStayOut, true)
        editor.message = "c, reworded"
        editor.onSave?()
        try await waitUntil { !reword.isEditing }

        XCTAssertEqual(try subjects(), ["c, reworded", "b", "a"])
        XCTAssertEqual(try repo.objectName("HEAD^{tree}"), tree)
        XCTAssertEqual(try repo.git("status", "--porcelain=v1"), "A  staged.txt")
        guard case .command(let command)? = tab.model.statusLine.notes.first else { return XCTFail("Missing Reword command") }
        XCTAssertEqual(command, "git commit --amend --only")

        let offer = try XCTUnwrap(tab.context.repositoryContext.undoOffer, "the amend can be undone from the status line")
        try await tab.model.state.worktree.undo(offer.step)
        XCTAssertEqual(try repo.objectName("HEAD"), before)
        XCTAssertEqual(try repo.git("status", "--porcelain=v1"), "A  staged.txt", "the soft reset leaves the staged file staged")
    }

    func testRewordHeadWithStackedBranchRebasesBothBranches() async throws {
        try repo.git("branch", "stacked")
        let commit = try XCTUnwrap(tab.model.state.history.commits.first { $0.subject == "c" })
        let host = FakeMessageHost()
        let reword = RewordUseCase(context: tab.context.repositoryContext, host: host, rebase: InteractiveRebaseUseCase(context: tab.context.repositoryContext))
        reword.begin(commit)
        let editor = try XCTUnwrap(host.editor)
        try await waitUntil { editor.canSave }
        editor.message = "c, reworded"
        editor.onSave?()
        try await waitUntil { !reword.isEditing }

        let rewritten = try repo.objectName("HEAD")
        XCTAssertNotEqual(rewritten, commit.id)
        XCTAssertEqual(try repo.objectName("stacked"), rewritten)
        XCTAssertEqual(try subjects(), ["c, reworded", "b", "a"])
        guard case .command(let command)? = tab.model.statusLine.notes.first else { return XCTFail("Missing Reword command") }
        XCTAssertEqual(command, "git rebase -i (reword \(commit.shortID))")
    }

    func testRewordRefusesToSaveWhenAMergeStartsDuringEditing() async throws {
        try repo.git("switch", "-c", "incoming")
        _ = try repo.commit("incoming", file: "incoming.txt")
        try repo.git("switch", "main")
        let commit = try XCTUnwrap(tab.model.state.history.commits.first { $0.subject == "c" })
        let host = FakeMessageHost()
        let reword = RewordUseCase(context: tab.context.repositoryContext, host: host, rebase: InteractiveRebaseUseCase(context: tab.context.repositoryContext))
        reword.delegate = tab.controller
        reword.begin(commit)
        let editor = try XCTUnwrap(host.editor)
        try await waitUntil { editor.canSave }
        try repo.git("merge", "--no-ff", "--no-commit", "incoming")
        editor.message = "c, reworded"
        editor.onSave?()
        try await waitUntil { !reword.isEditing || !self.tab.prompter.reports.isEmpty }

        XCTAssertTrue(reword.isEditing, "A running merge should leave the editor open for another try")
        XCTAssertFalse(editor.isSaving)
        XCTAssertEqual(tab.prompter.reports.count, 1)
        XCTAssertEqual(try repo.objectName("HEAD"), commit.id)
        XCTAssertEqual(try repo.objectName("MERGE_HEAD"), try repo.objectName("incoming"))
    }

    /// Saving the edited message of a commit below HEAD rewrites it and the commits above, keeping their subjects.
    func testRewordBelowHeadRewritesTheMessage() async throws {
        let host = FakeMessageHost()
        let commit = try XCTUnwrap(tab.model.state.history.commits.first { $0.subject == "b" })
        let reword = RewordUseCase(context: tab.context.repositoryContext, host: host, rebase: InteractiveRebaseUseCase(context: tab.context.repositoryContext))
        reword.delegate = tab.controller
        reword.begin(commit)
        let editor = try XCTUnwrap(host.editor)
        try await waitUntil { editor.canSave }
        editor.message = "b, reworded"
        editor.onSave?()
        try await waitUntil { (try? self.subjects()) == ["c", "b, reworded", "a"] }
        try await waitUntil { !reword.isEditing }
        XCTAssertEqual(host.refusals, 0)
        XCTAssertEqual(tab.prompter.reports, [])
    }

    /// The root commit has no parent to rebase from; the host is told so and no editor opens.
    func testRewordRefusedOnTheRootCommit() throws {
        let host = FakeMessageHost()
        let commit = try XCTUnwrap(tab.model.state.history.commits.first { $0.subject == "a" })
        let reword = RewordUseCase(context: tab.context.repositoryContext, host: host, rebase: InteractiveRebaseUseCase(context: tab.context.repositoryContext))
        reword.begin(commit)
        XCTAssertNil(host.editor)
        XCTAssertEqual(host.refusals, 1)
    }
}

/// A detail panel that hands out editors without views.
@MainActor
private final class FakeMessageHost: MessageEditingHost {
    private(set) var editor: FakeMessageEditor?
    private(set) var refusals = 0

    func beginEditingMessage(of commitID: ObjectName, message: String) -> (any MessageEditor)? {
        let editor = FakeMessageEditor(message: message)
        self.editor = editor
        return editor
    }

    func endEditingMessage() {
        editor?.isShown = false
    }

    func refuseEditing() {
        refusals += 1
    }
}

@MainActor
private final class FakeMessageEditor: MessageEditor {
    var message: String
    var canSave = false
    var isSaving = false
    var isShown = true
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?
    private(set) var note: RewordUseCase.Note?
    private(set) var problem: Error?

    init(message: String) {
        self.message = message
    }

    var isSaveEnabled: Bool { canSave && !isSaving }
    func focus() {}
    func showNote(_ note: RewordUseCase.Note) { self.note = note }
    func showProblem(_ error: Error) { problem = error }
}

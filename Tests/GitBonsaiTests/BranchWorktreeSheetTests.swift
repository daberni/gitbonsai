import GitBonsaiTestSupport
import AppKit
import GitEngine
import System
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

@MainActor
final class BranchWorktreeSheetTests: XCTestCase {
    func testHistoryWorktreeFromRemoteOnlyPillCreatesAttachedLocalBranch() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("gitbonsai-remote-pill-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: parent) }
        let repo = try FixtureRepo(at: parent.appendingPathComponent("repo"))
        let tip = try createRemoteWorktreeTip(in: repo)
        // A short start revision resolves to this tag before Git checks the remote-tracking ref.
        try repo.git("tag", "origin/feature/x", "main")
        let tab = TabFixture(repo)
        defer { tab.context.lifecycle.close() }
        try await tab.load()
        let parentWindow = SheetUI.parent(for: tab)
        defer { SheetUI.close(parentWindow) }

        let window = try await openWorktreeFromHistoryPill(at: tip, in: tab, on: parentWindow)
        let start = try SheetUI.control(RefPickerButton.self, identifiedBy: "branchWorktree.start", in: window)
        let name = try SheetUI.control(NSTextField.self, identifiedBy: "branchWorktree.name", in: window)
        let path = try SheetUI.control(NSTextField.self, identifiedBy: "branchWorktree.path", in: window)
        let create = try SheetUI.control(NSControl.self, identifiedBy: "branchWorktree.create", in: window)
        XCTAssertEqual(start.item?.ref?.rawValue, "refs/remotes/origin/feature/x")
        XCTAssertEqual(start.accessibilityValue() as? String, "origin/feature/x")
        XCTAssertEqual(name.stringValue, "feature/x")
        XCTAssertTrue(name.isEditable && name.isEnabled)
        let destination = FilePath(expandingTilde: path.stringValue)

        try await waitUntil { create.isEnabled }
        create.performClick(nil)
        try await waitUntil { parentWindow.attachedSheet == nil }
        XCTAssertEqual(try repo.git("-C", destination.string, "symbolic-ref", "HEAD"), "refs/heads/feature/x")
        XCTAssertEqual(try repo.git("-C", destination.string, "rev-parse", "HEAD"), tip.rawValue)
    }

    func testHistoryWorktreeKeepsRemoteStartWhenSuggestedLocalNameIsTaken() async throws {
        let repo = try FixtureRepo()
        defer { repo.remove() }
        let tip = try createRemoteWorktreeTip(in: repo)
        try repo.git("branch", "feature/x", "main")
        let tab = TabFixture(repo)
        defer { tab.context.lifecycle.close() }
        try await tab.load()
        let parentWindow = SheetUI.parent(for: tab)
        defer { SheetUI.close(parentWindow) }

        let window = try await openWorktreeFromHistoryPill(at: tip, in: tab, on: parentWindow)
        let start = try SheetUI.control(RefPickerButton.self, identifiedBy: "branchWorktree.start", in: window)
        let name = try SheetUI.control(NSTextField.self, identifiedBy: "branchWorktree.name", in: window)
        XCTAssertEqual(start.item?.ref?.rawValue, "refs/remotes/origin/feature/x")
        XCTAssertEqual(name.stringValue, "")
        XCTAssertTrue(name.isEditable && name.isEnabled)
    }

    func testHistoryWorktreeStartsAtCommitWhenTwoRemotesSharePill() async throws {
        let repo = try FixtureRepo()
        defer { repo.remove() }
        let tip = try createRemoteWorktreeTip(in: repo)
        try repo.git("update-ref", "refs/remotes/fork/feature/x", tip)
        let tab = TabFixture(repo)
        defer { tab.context.lifecycle.close() }
        try await tab.load()
        let parentWindow = SheetUI.parent(for: tab)
        defer { SheetUI.close(parentWindow) }

        let window = try await openWorktreeFromHistoryPill(at: tip, in: tab, on: parentWindow)
        let start = try SheetUI.control(RefPickerButton.self, identifiedBy: "branchWorktree.start", in: window)
        let name = try SheetUI.control(NSTextField.self, identifiedBy: "branchWorktree.name", in: window)
        XCTAssertEqual(start.item?.kind, .commit)
        XCTAssertEqual(start.item?.commit.id, tip)
        XCTAssertEqual(name.stringValue, "")
    }

    func testSidebarWorktreeKeepsExactRemoteAndSuggestsEditableLocalName() async throws {
        let repo = try FixtureRepo()
        defer { repo.remove() }
        let tip = try createRemoteWorktreeTip(in: repo)
        try repo.git("update-ref", "refs/remotes/fork/feature/x", tip)
        let tab = TabFixture(repo)
        defer { tab.context.lifecycle.close() }
        try await tab.load()
        let parentWindow = SheetUI.parent(for: tab)
        defer { SheetUI.close(parentWindow) }

        let remote = try tab.ref("fork/feature/x")
        let menu = tab.controller.sidebarMenu(for: .branch(remote))
        let window = try await openWorktree(from: menu, on: parentWindow)
        let start = try SheetUI.control(RefPickerButton.self, identifiedBy: "branchWorktree.start", in: window)
        let name = try SheetUI.control(NSTextField.self, identifiedBy: "branchWorktree.name", in: window)
        XCTAssertEqual(start.item?.ref?.rawValue, "refs/remotes/fork/feature/x")
        XCTAssertEqual(start.accessibilityValue() as? String, "fork/feature/x")
        XCTAssertEqual(name.stringValue, "feature/x")
        XCTAssertTrue(name.isEditable && name.isEnabled)
    }

    private func createRemoteWorktreeTip(in repo: FixtureRepo) throws -> ObjectName {
        try repo.commit("initial")
        try repo.git("switch", "--detach")
        let tip = try repo.commit("remote change", file: "remote.txt")
        try repo.git("update-ref", "refs/remotes/origin/feature/x", tip)
        try repo.git("switch", "main")
        return tip
    }

    private func openWorktreeFromHistoryPill(at tip: ObjectName, in tab: TabFixture, on parent: NSWindow) async throws -> NSWindow {
        let menu = tab.controller.pillMenu(for: tip, ref: .branch("feature/x"))
        return try await openWorktree(from: menu, on: parent)
    }

    private func openWorktree(from entries: [[MenuEntry]], on parent: NSWindow) async throws -> NSWindow {
        let menu = MenuAdapter.menu(entries)
        let item = try XCTUnwrap(menu.item(withTitle: "Create Worktree…"), "Expected the menu to offer Create Worktree…")
        menu.performActionForItem(at: menu.index(of: item))
        return try await SheetUI.presented(on: parent)
    }

    func testNewBranchDuringMergeLeavesHeadAndMergeInPlace() async throws {
        let repo = try FixtureRepo()
        defer { repo.remove() }
        try repo.commit("initial")
        try repo.git("switch", "-c", "incoming")
        try repo.commit("incoming", file: "incoming.txt")
        try repo.git("switch", "main")
        try repo.git("merge", "--no-ff", "--no-commit", "incoming")
        let tab = TabFixture(repo)
        defer { tab.context.lifecycle.close() }
        try await tab.load()
        let parentWindow = SheetUI.parent(for: tab)
        defer { SheetUI.close(parentWindow) }
        tab.controller.showBranchCreation(from: nil)

        let window = try await SheetUI.presented(on: parentWindow)
        let checkout = try SheetUI.control(LabeledCheckbox.self, identifiedBy: "branchWorktree.checkout", in: window)
        XCTAssertFalse(checkout.isOn)
        XCTAssertFalse(checkout.isEnabled)
        let name = try SheetUI.control(NSTextField.self, identifiedBy: "branchWorktree.name", in: window)
        let create = try SheetUI.control(NSControl.self, identifiedBy: "branchWorktree.create", in: window)
        SheetUI.enter("topic", in: name)
        try await waitUntil { create.isEnabled }
        create.performClick(nil)
        try await waitUntil { parentWindow.attachedSheet == nil }
        XCTAssertEqual(try repo.objectName("topic"), try repo.objectName("main"))
        XCTAssertEqual(try repo.git("branch", "--show-current"), "main")
        XCTAssertEqual(try repo.objectName("MERGE_HEAD"), try repo.objectName("incoming"))
    }

    func testMergeStartingWithBranchSheetOpenAllowsRetryWithoutCheckout() async throws {
        let repo = try FixtureRepo()
        defer { repo.remove() }
        try repo.commit("initial")
        try repo.git("switch", "-c", "incoming")
        try repo.commit("incoming", file: "incoming.txt")
        try repo.git("switch", "main")
        let tab = TabFixture(repo)
        defer { tab.context.lifecycle.close() }
        try await tab.load()
        let parentWindow = SheetUI.parent(for: tab)
        defer { SheetUI.close(parentWindow) }
        tab.controller.showBranchCreation(from: nil)

        let window = try await SheetUI.presented(on: parentWindow)
        let checkout = try SheetUI.control(LabeledCheckbox.self, identifiedBy: "branchWorktree.checkout", in: window)
        XCTAssertTrue(checkout.isOn)
        let name = try SheetUI.control(NSTextField.self, identifiedBy: "branchWorktree.name", in: window)
        let create = try SheetUI.control(NSControl.self, identifiedBy: "branchWorktree.create", in: window)
        SheetUI.enter("topic", in: name)
        try await waitUntil { create.isEnabled }
        try repo.git("merge", "--no-ff", "--no-commit", "incoming")
        create.performClick(nil)
        try await waitUntil { create.isEnabled && !checkout.isOn }
        XCTAssertFalse(checkout.isEnabled)
        XCTAssertTrue(parentWindow.attachedSheet === window)
        XCTAssertThrowsError(try repo.git("show-ref", "--verify", "refs/heads/topic"))
        create.performClick(nil)
        try await waitUntil { parentWindow.attachedSheet == nil }
        XCTAssertEqual(try repo.objectName("topic"), try repo.objectName("main"))
        XCTAssertEqual(try repo.git("branch", "--show-current"), "main")
        XCTAssertEqual(try repo.objectName("MERGE_HEAD"), try repo.objectName("incoming"))
    }

    func testBranchRejectedByGitCanBeRenamedAndRetriedInSameSheet() async throws {
        let repo = try FixtureRepo(name: "branch-sheet-retry")
        defer { repo.remove() }
        _ = try repo.commit("initial")
        let tab = TabFixture(repo)
        defer { tab.context.lifecycle.close() }
        try await tab.load()
        let parentWindow = SheetUI.parent(for: tab)
        defer { SheetUI.close(parentWindow) }
        tab.controller.showBranchCreation(from: nil)

        let window = try await SheetUI.presented(on: parentWindow)
        let create = try SheetUI.control(NSControl.self, identifiedBy: "branchWorktree.create", in: window)
        let failure = try SheetUI.control(NSTextField.self, identifiedBy: "branchWorktree.failure", in: window)
        let name = try SheetUI.control(NSTextField.self, identifiedBy: "branchWorktree.name", in: window)
        SheetUI.enter("topic", in: name)
        try await waitUntil { create.isEnabled }
        // Another writer creates the name after the sheet has loaded its branch list.
        try repo.git("branch", "topic")
        create.performClick(nil)

        try await waitUntil { !failure.isHiddenOrHasHiddenAncestor && create.isEnabled }
        XCTAssertTrue(parentWindow.attachedSheet === window)
        XCTAssertEqual(name.stringValue, "topic")
        XCTAssertEqual(try repo.git("branch", "--show-current"), "main")

        SheetUI.enter("topic-retry", in: name)
        try await waitUntil { create.isEnabled }
        create.performClick(nil)
        try await waitUntil { parentWindow.attachedSheet == nil }
        XCTAssertEqual(try repo.git("branch", "--show-current"), "topic-retry")
    }

    func testWorktreeRejectedByGitCanBeRetriedInSameSheet() async throws {
        let repo = try FixtureRepo(name: "worktree-sheet-retry")
        defer { repo.remove() }
        let head = try repo.commit("initial")
        try repo.git("branch", "topic")
        let tab = TabFixture(repo)
        defer { tab.context.lifecycle.close() }
        try await tab.load()
        let parentWindow = SheetUI.parent(for: tab)
        defer { SheetUI.close(parentWindow) }
        tab.controller.showWorktreeCreation(from: .ref(.localBranch("topic")))

        let occupied = FilePath(repo.path).appending("occupied")
        let destination = FilePath(repo.path).appending("linked")
        let window = try await SheetUI.presented(on: parentWindow)
        let create = try SheetUI.control(NSControl.self, identifiedBy: "branchWorktree.create", in: window)
        let failure = try SheetUI.control(NSTextField.self, identifiedBy: "branchWorktree.failure", in: window)
        let start = try SheetUI.control(RefPickerButton.self, identifiedBy: "branchWorktree.start", in: window)
        let path = try SheetUI.control(NSTextField.self, identifiedBy: "branchWorktree.path", in: window)
        XCTAssertEqual(start.accessibilityValue() as? String, "topic")
        SheetUI.enter(destination.string, in: path)
        try repo.git("worktree", "add", occupied.string, "topic")
        create.performClick(nil)

        try await waitUntil { !failure.isHiddenOrHasHiddenAncestor && create.isEnabled }
        XCTAssertTrue(parentWindow.attachedSheet === window)
        XCTAssertEqual(path.stringValue, destination.string)
        XCTAssertEqual(start.accessibilityValue() as? String, "topic")
        try repo.git("worktree", "remove", occupied.string)

        create.performClick(nil)
        try await waitUntil { parentWindow.attachedSheet == nil }
        XCTAssertEqual(try repo.git("-C", destination.string, "branch", "--show-current"), "topic")
        XCTAssertEqual(try repo.git("-C", destination.string, "rev-parse", "HEAD"), head.rawValue)
    }
}

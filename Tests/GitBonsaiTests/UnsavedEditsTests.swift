import AppKit
import GitBonsaiTestSupport
import GitEngine
import Hosting
import System
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Closing a tab or the window while a file has unsaved edits.
@MainActor
final class UnsavedEditsTests: XCTestCase {
    private var repo: FixtureRepo!
    private var suite = ""
    private var controller: MainWindowController!
    private var window: NSWindow { controller.window! }

    override func setUp() async throws {
        OffscreenTesting.prepared
        repo = try FixtureRepo(name: "unsaved-edits")
        try repo.commit("base", file: "a.txt", contents: "one\ntwo\n")
        try repo.git("worktree", "add", "-q", "linked", "-b", "linked")
        try repo.write("a.txt", "one\nchanged\n")
        suite = "app.gitbonsai.tests.\(UUID().uuidString)"
        let persistence = Persistence(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let settings = AppSettings(persistence: persistence)
        settings.fetchOnActivation = false
        settings.autoFetchMinutes = 0
        let context = AppContext(persistence: persistence, settings: settings, pasteboard: Pasteboard(pasteboard: NSPasteboard(name: NSPasteboard.Name(suite))), trash: Trash(move: repo.moveToTrash), avatarCacheDirectory: repo.url.appendingPathComponent(".git/avatars"), avatarTransport: NoAvatars(), accounts: HostingAccounts(tokens: NoTokens(), providers: []), trace: TraceSink(subsystem: "app.gitbonsai.tests"), updater: nil)
        controller = MainWindowController(context: context, openSettings: { _ in })
        window.isReleasedWhenClosed = false
        controller.openInitialTabs(arguments: [], folders: [FilePath(repo.path)])
        try await waitUntil { self.controller.tabs.active?.repository?.viewModel.state.status != nil }
        try await edit()
    }

    override func tearDown() async throws {
        SheetUI.dismiss(on: window)
        window.close()
        UserDefaults().removePersistentDomain(forName: suite)
        repo.remove()
    }

    private func edit() async throws {
        let tab = try XCTUnwrap(controller.tabs.active?.repository)
        tab.history.select(row: 0, scroll: true)
        try await waitUntil { tab.detail.files.list != nil }
        tab.detail.files.list?.onSelect?([FileSelection(path: "a.txt", originalPath: nil, source: .unstaged)])
        try await waitUntil { tab.diff.files.first?.diff?.hasText == true }
        tab.diff.edit()
        try await waitUntil { tab.diff.editor != nil }
        tab.diff.editor?.viewer.textView.insertText("typed ")
        XCTAssertTrue(controller.hasUnsavedWork)
    }

    private func answer(_ title: String) async throws {
        let sheet = try await SheetUI.presented(on: window)
        let buttons = SheetUI.descendants(of: try XCTUnwrap(sheet.contentView)).compactMap { $0 as? NSButton }
        try XCTUnwrap(buttons.first { $0.title == title }, "buttons: \(buttons.map(\.title))").performClick(nil)
        try await waitUntil { self.window.attachedSheet !== sheet }
        // The one who asked goes on only after the sheet is gone; until then a new request counts to the same question.
        try await Task.sleep(for: .milliseconds(100))
    }

    private var onDisk: String { get throws { try String(contentsOf: repo.url.appendingPathComponent("a.txt"), encoding: .utf8) } }

    func testClosingATabAsksAndSaves() async throws {
        controller.closeTab()
        try await answer("Cancel")
        XCTAssertNotNil(controller.tabs.active?.repository)
        XCTAssertTrue(controller.hasUnsavedWork)
        controller.closeTab()
        try await answer("Save")
        try await waitUntil { self.controller.tabs.active?.repository == nil }
        XCTAssertTrue(try onDisk.contains("typed "))
    }

    func testClosingTheWindowAsksAndGivesTheEditsUp() async throws {
        window.performClose(nil)
        try await answer("Cancel")
        XCTAssertTrue(window.isVisible)
        window.performClose(nil)
        try await answer("Don’t Save")
        try await waitUntil { !self.window.isVisible }
        XCTAssertEqual(try onDisk, "one\nchanged\n")
    }

    func testAWorktreeSwitchWaitsForTheAnswer() async throws {
        let tab = try XCTUnwrap(controller.tabs.active?.repository)
        let main = tab.viewModel.state.worktree.path
        let linked = try XCTUnwrap(tab.viewModel.state.snapshot.worktreesByBranch.values.first { $0.path != main })
        _ = tab.onSwitchWorktree?(linked)
        try await answer("Cancel")
        XCTAssertEqual(tab.viewModel.state.worktree.path, main)
        _ = tab.onSwitchWorktree?(linked)
        try await answer("Don’t Save")
        try await waitUntil { tab.viewModel.state.worktree.path == linked.path }
        XCTAssertNil(tab.diff.editor)
    }
}

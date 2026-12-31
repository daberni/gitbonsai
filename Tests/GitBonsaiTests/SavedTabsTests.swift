import AppKit
import GitBonsaiTestSupport
import GitEngine
import Hosting
import System
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Saved tabs whose folder cannot be opened at launch.
@MainActor
final class SavedTabsTests: XCTestCase {
    private var base: URL!
    private var suite = ""
    private var persistence: Persistence!
    private var window: MainWindowController?

    override func setUp() async throws {
        OffscreenTesting.prepared
        base = FileManager.default.temporaryDirectory.appendingPathComponent("gitbonsai-saved-tabs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // Saved paths are the ones git reports, without symbolic links.
        base = URL(fileURLWithPath: try XCTUnwrap(realpath(base.path, nil).map { String(cString: $0) }), isDirectory: true)
        for name in ["a", "b", "c"] { try FixtureRepo(at: base.appendingPathComponent(name)).commit(name) }
        suite = "app.gitbonsai.tests.\(UUID().uuidString)"
        persistence = Persistence(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    override func tearDown() async throws {
        closeWindow()
        UserDefaults().removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: base)
    }

    private func path(_ name: String) -> FilePath {
        FilePath(base.appendingPathComponent(name).path)
    }

    private var saved: [String] { SessionStore(defaults: persistence.defaults).openTabs.compactMap { $0.lastComponent?.string } }

    private func closeWindow() {
        if let sheet = window?.window?.attachedSheet { window?.window?.endSheet(sheet) }
        window?.window?.close()
        window = nil
    }

    private func launch() async throws {
        closeWindow()
        let settings = AppSettings(persistence: persistence)
        settings.fetchOnActivation = false
        settings.autoFetchMinutes = 0
        let context = AppContext(persistence: persistence, settings: settings, pasteboard: Pasteboard(pasteboard: NSPasteboard(name: NSPasteboard.Name(suite))), trash: Trash { _ in XCTFail("Opening tabs discards nothing") }, avatarCacheDirectory: base.appendingPathComponent("avatars"), avatarTransport: NoAvatars(), accounts: HostingAccounts(tokens: NoTokens(), providers: []), trace: TraceSink(subsystem: "app.gitbonsai.tests"), updater: nil)
        let main = MainWindowController(context: context, openSettings: { _ in })
        main.window?.isReleasedWhenClosed = false
        window = main
        main.openInitialTabs(arguments: [], folders: [])
        try await waitUntil { main.window?.isVisible == true }
    }

    private var titles: [String] { window?.tabs.tabs.map(\.title) ?? [] }
    private var opened: [String] { window?.tabs.tabs.filter { $0.repository != nil }.map(\.title) ?? [] }

    private func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    /// What the active tab says instead of showing a repository.
    private var shownText: String { views(NSTextField.self, in: window?.tabs.active?.view).map(\.stringValue).joined(separator: "\n") }

    private func retry() throws {
        try XCTUnwrap(views(NSButton.self, in: window?.tabs.active?.view).first { $0.accessibilityIdentifier() == "tab.retry" }).performClick(nil)
    }

    private func move(_ name: String, to other: String) throws {
        try FileManager.default.moveItem(at: base.appendingPathComponent(name), to: base.appendingPathComponent(other))
    }

    func testATabThatCannotBeOpenedKeepsItsPlaceAndOpensOnRetry() async throws {
        SessionStore(defaults: persistence.defaults).saveTabs(["a", "b", "c"].map(path), active: 1)
        try move("b", to: "away")

        try await launch()
        XCTAssertEqual(titles, ["a", "b", "c"])
        XCTAssertEqual(opened, ["a", "c"])
        XCTAssertEqual(window?.tabs.activeIndex, 1)
        XCTAssertEqual(window?.window?.title, "b")
        XCTAssertEqual(saved, ["a", "b", "c"])
        XCTAssertTrue(shownText.contains("/b no longer exists."), shownText)
        XCTAssertNil(window?.window?.attachedSheet, "the tab says it, no alert")

        try move("away", to: "b")
        let config = base.appendingPathComponent("b/.git/config")
        let intact = try Data(contentsOf: config)
        try "[core\n".write(to: config, atomically: true, encoding: .utf8)
        try retry()
        try await waitUntil { self.shownText.contains("bad config line 1") }
        XCTAssertEqual(opened, ["a", "c"])

        try intact.write(to: config)
        try retry()
        try await waitUntil { self.opened == ["a", "b", "c"] }
        XCTAssertEqual(window?.tabs.activeIndex, 1)
        XCTAssertEqual(saved, ["a", "b", "c"])
    }

    func testAFailedTabClosesAndMovesLikeAnyOther() async throws {
        SessionStore(defaults: persistence.defaults).saveTabs(["a", "b", "c"].map(path), active: 1)
        try move("b", to: "away")
        try await launch()

        try SheetUI.first(TabBarView.self, in: XCTUnwrap(window?.window?.contentView?.superview)).onMove?(1, 2)
        XCTAssertEqual(saved, ["a", "c", "b"])
        window?.closeTab()
        XCTAssertEqual(saved, ["a", "c"])

        try await launch()
        XCTAssertEqual(titles, ["a", "c"], "closed, it does not come back")
    }

    func testOpeningTheFolderAgainFillsItsTab() async throws {
        SessionStore(defaults: persistence.defaults).saveTabs(["a", "b"].map(path), active: 0)
        try move("b", to: "away")
        try await launch()
        try move("away", to: "b")
        window?.open(paths: [path("b")], activate: 0)
        try await waitUntil { self.opened == ["a", "b"] }
        XCTAssertEqual(titles, ["a", "b"])
        XCTAssertEqual(window?.tabs.activeIndex, 1)
    }

    func testRetryShowsTheTabOfTheRepositoryTheFolderLiesInNow() async throws {
        try FixtureRepo(at: base.appendingPathComponent("a/inner")).commit("inner")
        SessionStore(defaults: persistence.defaults).saveTabs(["a", "a/inner"].map(path), active: 1)
        try move("a/inner", to: "away")
        try await launch()
        XCTAssertEqual(titles, ["a", "inner"])
        try FileManager.default.createDirectory(at: base.appendingPathComponent("a/inner"), withIntermediateDirectories: true)
        try retry()
        try await waitUntil { self.titles == ["a"] }
        XCTAssertEqual(window?.tabs.activeIndex, 0)
        XCTAssertEqual(saved, ["a"])
    }

    func testAFolderOpenedByHandGetsAnAlertAndNoTab() async throws {
        SessionStore(defaults: persistence.defaults).saveTabs([path("a")], active: 0)
        try await launch()
        try FileManager.default.createDirectory(at: base.appendingPathComponent("plain"), withIntermediateDirectories: true)
        window?.open(paths: [path("plain")], activate: 0)
        try await waitUntil { self.window?.window?.attachedSheet != nil }
        let told = views(NSTextField.self, in: window?.window?.attachedSheet?.contentView).map(\.stringValue).joined(separator: "\n")
        XCTAssertTrue(told.contains("/plain isn't inside a repository."), told)
        XCTAssertEqual(titles, ["a"])
    }
}

import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// A stopped merge with one file resolved on disk and one open conflict: only a choice about that one file may replace its text.
@MainActor
final class ResolvedConflictTests: XCTestCase {
    private var repo: FixtureRepo!
    private var tab: TabFixture!

    override func setUp() async throws {
        repo = try FixtureRepo(name: "resolved-conflict")
        try StoppedMergeFixture.make(in: repo, conflicts: ["a.txt", "b.txt"])
        tab = TabFixture(repo)
        try await tab.load()
    }

    override func tearDown() async throws {
        tab.context.lifecycle.close()
        repo.remove()
    }

    private var status: RepositoryStatus? { tab.model.state.status }

    private func resolveByHand() async throws {
        try repo.write("a.txt", StoppedMergeFixture.resolution)
        await tab.model.loader.refresh(notes: [], focus: .current)
    }

    private func open(_ path: String) {
        tab.controller.detail.files.selectedFiles = [FileSelection(path: path, originalPath: nil, source: .unstaged)]
        tab.controller.showConflict(path)
    }

    private func contents(_ path: String) throws -> String {
        try String(contentsOf: repo.url.appendingPathComponent(path), encoding: .utf8)
    }

    private func item(_ title: String, in menu: [[MenuEntry]]) throws -> NSMenuItem {
        let items = MenuAdapter.menu(menu).items
        return try XCTUnwrap(items.first { $0.title.replacingOccurrences(of: "\u{FFFC}", with: "") == title }, "no \(title) in \(items.map(\.title))")
    }

    private func choose(_ title: String, in menu: [[MenuEntry]]) throws {
        let item = try item(title, in: menu)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
    }

    func testBulkActionsKeepTheResolvedFile() async throws {
        try await resolveByHand()
        for title in ["Accept feature", "Delete File"] {
            for menu in [tab.controller.resolveAllConflictsMenu(), tab.controller.conflictMenu(for: ["a.txt", "b.txt"], sides: tab.model.state.conflictSides)] {
                try choose(title, in: menu)
                try await waitUntil { self.status?.conflicted.map(\.path) == ["a.txt"] }
                XCTAssertEqual(try contents("a.txt"), StoppedMergeFixture.resolution, title)
                try repo.git("checkout", "-m", "--", "b.txt")
                await tab.model.loader.refresh(notes: [], focus: .current)
            }
        }
        XCTAssertFalse(try item("Open in Merge Tool", in: tab.controller.conflictMenu(for: ["a.txt"], sides: tab.model.state.conflictSides)).isEnabled)
    }

    /// With the resolved file as the only one left, "Resolve all" is still no choice about that file.
    func testBannerStagesTheResolvedFilesOnceNoConflictIsOpen() async throws {
        try await resolveByHand()
        func step() -> CommandRules.OperationStep { CommandRules.operationStep(tab.model.state.commandState, stop: nil) }
        XCTAssertEqual(step(), .resolve)
        try choose("Accept feature", in: tab.controller.resolveAllConflictsMenu())
        try await waitUntil { self.status?.openConflicts.isEmpty == true }
        XCTAssertEqual(step(), .markResolved)
        XCTAssertNotNil(CommandRules.continueOperation(tab.model.state.commandState))
        XCTAssertFalse(MenuAdapter.menu(tab.controller.resolveAllConflictsMenu()).items.contains { $0.title.contains("Accept") })
        tab.controller.operationBannerDidRequestMarkAllResolved()
        try await waitUntil { self.status?.hasConflicts == false }
        XCTAssertEqual(step(), .continue)
        XCTAssertEqual(try repo.git("show", ":a.txt") + "\n", StoppedMergeFixture.resolution)
    }

    /// The file is resolved in an editor while the conflict view already has a decision of its own.
    func testConflictViewStagesTheFileAsItWasEdited() async throws {
        let conflicts = try XCTUnwrap(tab.controller.conflicts)
        open("a.txt")
        try await waitUntil { conflicts.session != nil }
        conflicts.unified.onLink?("take/\(try XCTUnwrap(conflicts.session).current)/ours")
        conflicts.header.onOpenWindow?()
        try await resolveByHand()
        // The merge window is still open and its result complete.
        try XCTUnwrap(shownMergeWindow).onMarkResolved?()
        try await waitUntil { conflicts.conflict?.content == .resolved(StoppedMergeFixture.resolution) }
        XCTAssertNil(shownMergeWindow)
        XCTAssertEqual(conflicts.header.resolve.title, "Mark resolved")
        conflicts.header.onMarkResolved?()
        try await waitUntil { self.status?.conflicted.map(\.path) == ["b.txt"] }
        XCTAssertEqual(try repo.git("show", ":a.txt") + "\n", StoppedMergeFixture.resolution)
    }

    func testRestoringMarkersInTheViewOpensTheConflict() async throws {
        let conflicts = try XCTUnwrap(tab.controller.conflicts)
        try await resolveByHand()
        open("a.txt")
        try await waitUntil { conflicts.conflict?.content == .resolved(StoppedMergeFixture.resolution) }
        XCTAssertEqual(conflicts.header.resolve.menu.items.map(\.title), ["Mark resolved", "Restore Conflict Markers"])
        conflicts.header.onRestoreMarkers?()
        try await waitUntil { conflicts.session?.resolution.openConflicts == 1 }
        XCTAssertEqual(status?.openConflicts.count, 2)
    }
}

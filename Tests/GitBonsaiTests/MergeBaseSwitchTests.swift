import AppKit
import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// The switch between Changes and Remerge Diff in a merge commit's details.
@MainActor
final class MergeBaseSwitchTests: XCTestCase {
    private var repo: FixtureRepo!
    private var fixture: TabFixture!
    private var window: NSWindow!
    private var detail: DetailView { fixture.controller.detail }
    private var paths: [String] { detail.files.list?.models.map(\.selection.path) ?? [] }

    /// "merge" resolves a conflict in both.txt and takes side.txt as it is; "octopus" above it merges two branches at once.
    override func setUp() async throws {
        repo = try FixtureRepo(name: "merge-base-switch")
        try repo.commit("base", file: "both.txt", contents: "base\n")
        try repo.git("switch", "-q", "-c", "side")
        try repo.write("side.txt", "side\n")
        try repo.commit("side", file: "both.txt", contents: "theirs\n")
        try repo.git("switch", "-q", "main")
        try repo.commit("main", file: "both.txt", contents: "ours\n")
        _ = try? repo.git("merge", "-q", "side")
        try repo.commit("merge", file: "both.txt", contents: "resolved\n")
        try repo.git("tag", "merge")
        for branch in ["one", "two"] {
            try repo.git("switch", "-q", "-c", branch, "merge")
            try repo.commit(branch, file: "\(branch).txt")
        }
        try repo.git("switch", "-q", "main")
        try repo.commit("ahead", file: "ahead.txt")
        try repo.git("merge", "-q", "-m", "octopus", "one", "two")
        fixture = TabFixture(repo)
        window = Snapshot.window(for: fixture.controller.view, size: CGSize(width: 1200, height: 700), appearance: .aqua)
        try await fixture.load()
    }

    override func tearDown() async throws {
        window.close()
        repo.remove()
    }

    private func select(_ revision: String) async throws -> Commit {
        let row = try fixture.row(of: repo.objectName("\(revision)^{commit}"))
        fixture.controller.history.select(row: row, scroll: true)
        try await waitUntil { !self.detail.model.isBusy }
        return fixture.model.state.history.commits[row]
    }

    private var baseSwitch: NSSegmentedControl? {
        func find(in view: NSView) -> NSSegmentedControl? {
            if let control = view as? NSSegmentedControl, control.accessibilityIdentifier() == "detail.merge.base" { return control }
            return view.subviews.lazy.compactMap(find).first
        }
        return find(in: detail)
    }

    private func choose(_ segment: Int) async throws {
        let control = try XCTUnwrap(baseSwitch)
        control.selectedSegment = segment
        control.sendAction(control.action, to: control.target)
        try await waitUntil { !self.detail.model.isBusy }
    }

    /// The open diff moves to the same file against the other base and closes when that does not list it; a redraw of the merge keeps the choice.
    func testSwitchReplacesFilesAndMovesTheOpenDiff() async throws {
        let controller = fixture.controller
        let merge = try await select("merge")
        XCTAssertEqual(paths, ["both.txt", "side.txt"], "the first parent is the default")
        controller.openFile(FileSelection(path: "both.txt", originalPath: nil, source: .commit(merge)))
        try await waitUntil { controller.diff.selection != nil }

        try await choose(1)
        XCTAssertEqual(paths, ["both.txt"])
        try await waitUntil { controller.diff.selection?.source == .commit(merge, against: .automaticMerge) }
        controller.showDetail(for: controller.history.selectedRows.first, keepingFile: true)
        try await waitUntil { !self.detail.model.isBusy }
        XCTAssertEqual(baseSwitch?.selectedSegment, 1)
        XCTAssertEqual(paths, ["both.txt"])

        try await choose(0)
        controller.openFile(FileSelection(path: "side.txt", originalPath: nil, source: .commit(merge)))
        try await waitUntil { controller.diff.selection?.path == "side.txt" }
        try await choose(1)
        XCTAssertTrue(controller.historyPane.current === controller.history.view)
    }

    func testOnlyMergesOfTwoParentsOfferIt() async throws {
        _ = try await select("main")
        XCTAssertNil(baseSwitch, "octopus")
        _ = try await select("one")
        XCTAssertNil(baseSwitch, "no merge")
    }

    /// A failed read must not look like a merge without anything changed by hand.
    func testFailedReadSaysSo() async throws {
        _ = try await select("merge")
        try FileManager.default.removeItem(at: repo.url.appendingPathComponent(".git/objects"))
        try await choose(1)
        XCTAssertEqual(paths, [])
        XCTAssertTrue(try SheetUI.first(FileListSummary.self, in: detail).stringValue.hasPrefix("The files could not be read: "))
    }
}

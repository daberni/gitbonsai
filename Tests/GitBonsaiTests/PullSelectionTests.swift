import GitBonsaiTestSupport
import AppKit
import XCTest
import GitEngine
@testable import GitBonsai
@testable import GitBonsaiCore

/// A pull moves HEAD; a selection on the old HEAD follows it, any other selection stays.
@MainActor
final class PullSelectionTests: XCTestCase {
    func testSelectedHeadFollowsEveryPullMode() async throws {
        for mode in PullMode.allCases {
            let (origin, clone) = try makeClone(name: "pull-selection-\(mode)")
            defer { origin.remove(); clone.remove() }
            // A local commit makes merge and rebase do real work; fast-forward only needs a clean fast-forward.
            if mode != .fastForwardOnly { try clone.commit("Local", file: "local.txt", contents: "local\n") }
            try origin.commit("Upstream", file: "upstream.txt", contents: "upstream\n")
            try await assertPull(clone, mode: mode, selectingHead: true)
        }
    }

    func testOtherSelectionStays() async throws {
        let (origin, clone) = try makeClone(name: "pull-selection-other")
        defer { origin.remove(); clone.remove() }
        try origin.commit("Upstream", file: "upstream.txt", contents: "upstream\n")
        try await assertPull(clone, mode: .fastForwardOnly, selectingHead: false)
    }

    /// The file watcher can refresh while git still pulls and take in the new HEAD first; the selection follows all the same.
    func testSelectedHeadFollowsAfterAnEarlierRefresh() async throws {
        let (origin, clone) = try makeClone(name: "pull-selection-watcher")
        defer { origin.remove(); clone.remove() }
        try origin.commit("Upstream", file: "upstream.txt", contents: "upstream\n")
        let fixture = TabFixture(clone)
        let controller = fixture.controller
        let window = Snapshot.window(for: controller.view, size: CGSize(width: 1200, height: 500), appearance: .aqua)
        defer { window.close() }
        fixture.model.loader.load()
        try await waitUntil { !fixture.model.loader.isLoading && fixture.model.state.history.commitCount > 0 }
        let before = try XCTUnwrap(fixture.model.state.headSHA)
        controller.history.navigate(to: before)
        try await waitUntil { controller.history.selectedID == before }

        _ = try clone.git("pull", "-q", "--ff-only")
        await fixture.model.loader.refresh()
        XCTAssertEqual(controller.history.selectedID, before, "a refresh of its own keeps the selection")
        await fixture.model.loader.refresh(focus: .followSelectedHead(from: before))
        XCTAssertEqual(controller.history.selectedID, try clone.objectName("HEAD"))
    }

    private func makeClone(name: String) throws -> (FixtureRepo, FixtureRepo) {
        let origin = try FixtureRepo(name: name)
        for index in 0..<4 { try origin.commit("Commit \(index)", contents: "\(index)\n") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gitbonsai-\(name)-clone-\(UUID().uuidString)", isDirectory: true)
        _ = try origin.git("clone", "-q", origin.url.path, url.path)
        let clone = FixtureRepo(existing: url)
        _ = try clone.git("config", "user.name", "Fixture")
        _ = try clone.git("config", "user.email", "fixture@example.com")
        return (origin, clone)
    }

    private func assertPull(_ repo: FixtureRepo, mode: PullMode, selectingHead: Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let fixture = TabFixture(repo)
        let controller = fixture.controller
        let window = Snapshot.window(for: controller.view, size: CGSize(width: 1200, height: 500), appearance: .aqua)
        defer { window.close() }
        try await fixture.load()
        let originalHead = try XCTUnwrap(fixture.model.state.headSHA)
        let selected = try repo.objectName(selectingHead ? "HEAD" : "HEAD~1")
        controller.history.navigate(to: selected)
        try await waitUntil { controller.history.selectedID == selected }

        let id = mode == fixture.model.state.snapshot.defaultPullMode ? CommandSpec.pull.id : "pull.\(mode)"
        let command = try XCTUnwrap(controller.allCommands().first { $0.id == id })
        XCTAssertTrue(command.isEnabled, "\(mode)", file: file, line: line)
        guard case .run(let perform) = command.action else { return XCTFail("Expected a Pull action", file: file, line: line) }
        perform()
        try await waitUntil { fixture.model.state.headSHA != originalHead && !fixture.model.state.remoteActivity.isRunning(.pull) }
        let head = try repo.objectName("HEAD")
        XCTAssertNotEqual(head, selected, "\(mode)", file: file, line: line)
        XCTAssertEqual(controller.history.selectedID, selectingHead ? head : selected, "\(mode)", file: file, line: line)
    }
}
